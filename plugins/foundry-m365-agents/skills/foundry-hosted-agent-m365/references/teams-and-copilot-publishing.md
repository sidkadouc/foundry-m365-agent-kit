# Publication Teams et Microsoft 365 Copilot

Un hosted agent Foundry expose un point de terminaison stable ; la publication Teams et Microsoft 365 Copilot enregistre le manifeste d'application sur ce point de terminaison sans nécessiter de ressource Azure Bot Service séparée `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot, vérifié 2026-12).

## Deux portées de publication natives (`Shared` vs `Tenant`)

L'API REST `POST {projectEndpoint}/agents/{agentName}/microsoft365/publish?api-version=v1` (jeton audience `https://ai.azure.com/.default`) ou le portail Foundry propose deux portées `[DOCUMENTÉ]` `[PROUVÉ]` :

| Portée (`publishScope`) | Portail Foundry | Schéma d'autorisation | Approbation admin M365 | Qui peut utiliser l'agent |
| --- | --- | --- | --- | --- |
| `Shared` | *Just you* | `BotServiceRbac` | Non requise | L'auteur (visible sous *Your agents*) + pilotes disposant des rôles Foundry (`Foundry User` projet + `Foundry Agent Consumer` sur l'agent) `[PROUVÉ]` `[DOCUMENTÉ]` |
| `Tenant` | *People in your organization* | `BotServiceTenant` | Requise dans M365 Admin Center (**Agents > Requests**) | Utilisateurs du tenant selon les stratégies d'applications Teams/M365 (*Built by your org*) `[DOCUMENTÉ]` |

Règles et pièges vérifiés sur la publication REST `[PROUVÉ]` `[DOCUMENTÉ]` :

- **Le schéma d'autorisation existant n'est jamais écrasé par `publish`** `[DOCUMENTÉ]` `[PROUVÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot-virtual-network, vérifié 2026-12) : si un agent déjà publié en `Shared` (`BotServiceRbac`) est republié en `Tenant`, son endpoint conserve `BotServiceRbac`. Il faut explicitement `PATCH` `agent_endpoint.authorization_schemes` pour basculer vers `BotServiceTenant`.
- **`performBotRegistration: false`** `[PROUVÉ]` : passer `false` si `azd deploy` a déjà enregistré le bot pour éviter un doublon d'enregistrement.
- **`appVersion` strictement croissant** `[PROUVÉ]` `[DOCUMENTÉ]` : incrémenter `appVersion` (`major.minor.patch`) à chaque nouvelle soumission de métadonnées (nom, icônes, descriptions). Une simple mise à jour de code de l'agent **ne nécessite aucune republication** : `azd deploy` suffit.
- **Rôle minimal pour les testeurs (`Shared` / `BotServiceRbac`)** `[PROUVÉ]` : attribuer **`Foundry User`** sur le projet et **`Foundry Agent Consumer`** sur la portée `<projectResourceId>/agents/<agentName>` (action minimale `Microsoft.CognitiveServices/accounts/AIServices/endpoints/interact/action`, délai de cache ~120 s).
- **Déploiement pilote dans Teams Admin Center** `[PROUVÉ]` : privilégier le mode centré sur l'application (**Manage apps > Edit installations**) ou une stratégie dédiée au groupe pilote ; ne jamais modifier la stratégie globale d'organisation pour un POC.

### Charge utile REST de publication (`Shared` ou `Tenant`)

```json
{
  "agentDisplayName": "Mon Assistant",
  "publishScope": "Shared",
  "publishAsAutopilot": false,
  "appVersion": "1.0.0",
  "shortDescription": "Assistant métier hébergé sur Microsoft Foundry.",
  "fullDescription": "Description complète visible dans le catalogue d'applications.",
  "developerName": "Mon Organisation",
  "developerWebsiteUrl": "https://www.example.com",
  "privacyUrl": "https://www.example.com/privacy",
  "termsOfUseUrl": "https://www.example.com/terms",
  "performBotRegistration": false
}
```

Avant de basculer un agent existant de `Shared` vers `Tenant`, mettre à jour le schéma d'autorisation par `PATCH {projectEndpoint}/agents/{agentName}?api-version=v1` (`Content-Type: application/merge-patch+json`) avec `"authorization_schemes": [{"type": "BotServiceTenant"}]` `[DOCUMENTÉ]` `[PROUVÉ]`.

## Paquet généré (`appPackage.zip`) vs paquet personnel personnalisé

`azd deploy` génère automatiquement un `appPackage.zip` multi-portées (`personal`, `team`, `groupChat`, `copilot`) avec des métadonnées génériques `[PROUVÉ]`. Pour un pilote 1:1 strict sans ouvrir l'agent aux canaux d'équipe :

1. Utiliser un script de personnalisation (ou l'option *Download & customize* / `POST .../microsoft365/zip?api-version=v1`) qui **lit** `appPackage.zip` sans l'écraser et produit un ZIP dédié `[PROUVÉ]`.
2. **Conserver intacts** les identifiants générés par Foundry : `id`, `bots[0].botId`, `webApplicationInfo.id` et `copilotAgents.customEngineAgents[0].id` `[DOCUMENTÉ]` `[PROUVÉ]`.
3. Restreindre `bots[0].scopes` à `["personal"]`, retirer `supportsChannelFeatures`, incrémenter `version`, ajuster `name`, `description`, `developer` et les icônes (`192x192` couleur, `32x32` monochrome) `[PROUVÉ]`.
4. Conserver la section `copilotAgents.customEngineAgents` si l'exposition dans Microsoft 365 Copilot est souhaitée `[PROUVÉ]`.
5. Charger en local/pilote via Teams (**Apps > Manage your apps > Upload a custom app**) ou `atk install --file-path <pkg>.zip --scope Personal` (le jeton Graph d'Azure CLI renvoie typiquement HTTP `403` sur le catalogue d'applications Teams) `[PROUVÉ]`.

## Différences critiques entre le canal Teams et le canal Microsoft 365 Copilot

| Critère | Canal Teams 1:1 | Canal Microsoft 365 Copilot (Custom Engine Agent) |
| --- | --- | --- |
| `channelId` | `msteams` `[PROUVÉ]` | `msteams:COPILOT` `[PROUVÉ]` |
| `conversationType` | `personal` `[PROUVÉ]` | **`groupChat` même pour un échange individuel !** `[PROUVÉ]` |
| Notifications proactives 1:1 | Oui (via `ConversationReference` stockée) `[PROUVÉ]` | **Non** — ne jamais mémoriser ni pousser sur un fil Copilot `[PROUVÉ]` |
| Écran d'accueil à l'installation | Oui (avec déduplication) `[PROUVÉ]` | **À ignorer** sur `installationUpdate`/`membersAdded` (sinon double/triple accueil ; utiliser les *conversation starters* du manifeste) `[PROUVÉ]` |
| Streaming natif | Oui (`context.streaming_response`) `[PROUVÉ]` | Comportement variable ; prévoir repli sur `send_activity` `[DÉDUIT]` |
| Sensibilité à la latence | Tolérant avec indicateur de frappe / streaming `[PROUVÉ]` | Affiche un bandeau *« may still be processing »* au-delà de ~15 s (cold start ~5–6 s + tour multi-outils) `[PROUVÉ]` |
| Citations natives Foundry | Non prises en charge `[DOCUMENTÉ]` | Non prises en charge → rendre les liens sources en Markdown ou carte adaptative `[PROUVÉ]` |

**Piège vécu critique** `[PROUVÉ]` : un handler qui rejette tout message dont `conversationType != "personal"` bloque silencieusement Microsoft 365 Copilot (l'agent répond « impossible de vous identifier »). Autoriser explicitement :

```python
is_teams_personal = channel_id == "msteams" and conversation_type == "personal"
is_copilot_thread = channel_id == "msteams:COPILOT"
if not (is_teams_personal or is_copilot_thread):
    # Refuser les canaux d'équipe non supportés
    ...
```

## Modèle complémentaire : Agent déclaratif + MCP App pour Copilot

Pour afficher dans Copilot Chat des **widgets interactifs riches** (HTML/Fluent 2 au-delà des cartes adaptatives), un modèle complémentaire validé consiste à associer `[PROUVÉ]` :

- un **agent déclaratif M365** (`manifest.json` + `declarativeAgent.json` + `ai-plugin.json`) connecté à un serveur MCP distant (ex. Azure Container Apps) via `OAuthPluginVault` ;
- un **pont serveur-à-serveur** vers `POST /invocations` du hosted agent (jeton Entra de l'identité managée + signature HMAC-SHA256 avec fenêtre d'horodatage ≤ 300 s) afin que toute mutation déclenchée depuis le widget Copilot pousse une notification proactive dans Teams 1:1.

Points de vigilance sur ce complément `[PROUVÉ]` :
- L'API Developer Portal d'enregistrement OAuth (`teams.microsoft.com/api/platform/v1.0/oAuthConfigurations`) exige un flux *device code* avec le client officiel Agents Toolkit.
- Autoriser côté serveur MCP l'origine CORS du moteur de rendu des widgets (`https://<sha256(mcp_host)>.widget-renderer.usercontent.microsoft.com`).

## Exposition Teams sur un projet Foundry en réseau privé (VNet)

Microsoft 365 et Teams **ne supportent pas Private Link** pour appeler les agents : la route Activity doit être joignable publiquement `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot-virtual-network, vérifié 2026-12) :

- La publication depuis le portail Foundry est indisponible lorsque `publicNetworkAccess=Disabled` `[DOCUMENTÉ]`.
- Utiliser l'API REST depuis un poste/pipeline joignant l'endpoint privé :
  1. `PATCH .../agents/{agent}?api-version=v1` avec `protocol_configuration.activity.enable_m365_public_endpoint: true` et le schéma d'autorisation voulu ;
  2. `POST .../agents/{agent}/microsoft365/publish?api-version=v1` (ou `/zip` pour inspecter avant soumission).
- Cette option ouvre **uniquement** la route Activity avec filtrage d'IP sources Bot Service / Microsoft 365 géré par Foundry ; les API de gestion et `/invocations` restent privées `[DOCUMENTÉ]`.
- Côté sortie pare-feu (`snet-agent`), autoriser HTTPS 443 vers `login.botframework.com`, `api.botframework.com` et `smba.trafficmanager.net` pour que l'agent puisse livrer ses réponses vers Teams `[DOCUMENTÉ]` `[DÉDUIT]`.

## Sources

- *Publish agents to Microsoft Copilot and Microsoft Teams* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot (vérifié 2026-12)
- *Publish agents to Microsoft 365 and Teams by using the REST API* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot-virtual-network (vérifié 2026-12)
