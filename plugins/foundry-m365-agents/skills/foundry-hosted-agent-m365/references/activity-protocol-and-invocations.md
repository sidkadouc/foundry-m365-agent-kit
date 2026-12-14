# Protocole Activity natif et route `/invocations`

Ce guide détaille le câblage Python d'un hosted agent Microsoft Foundry combinant le protocole **Activity natif** (trafic utilisateur Teams et Microsoft 365 Copilot) et la route **`/invocations`** (routines planifiées, sondes de diagnostic, réinitialisations et ponts serveur-à-serveur).

## Dépendances Python recommandées

- Installer **`azure-ai-agentserver-activity>=1.0,<2`** (1.0.0 GA) `[PROUVÉ]` `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/python/api/overview/azure/ai-agentserver-activity-readme?view=azure-python, vérifié 2026-12). Ce paquet apporte transitivement `azure-ai-agentserver-core`, `microsoft-agents-hosting-core` et `microsoft-agents-activity` (1.9.x).
- Côté orchestration LLM, éviter le méta-paquet `agent-framework` (qui tire `[all]`) et le paquet déprécié `agent-framework-azure-ai` ; épingler explicitement `agent-framework-core`, `agent-framework-foundry` et `agent-framework-openai` `[PROUVÉ]`.
- Sur certains modèles de raisonnement récents appelés via Responses API (`OpenAIChatClient`), appeler l'endpoint au niveau du **compte Foundry** (`https://<compte>.services.ai.azure.com`) plutôt que l'endpoint projet (`/api/projects/<projet>`), car l'endpoint projet peut renvoyer une réponse vide `[PROUVÉ]`.

## Composer `/activity/messages` et `/invocations` sur un même hôte

`ActivityAgentServerHost` accepte des routes Starlette personnalisées enregistrées avant les routes Activity `[PROUVÉ]` `[DOCUMENTÉ]` :

```python
from starlette.requests import Request
from starlette.responses import JSONResponse
from starlette.routing import Route
from azure.ai.agentserver.activity import ActivityAgentServerHost

async def handle_invocations(request: Request) -> JSONResponse:
    raw = await request.json()
    payload = raw.get("input") if isinstance(raw.get("input"), dict) else raw
    task = str(payload.get("task") or "")
    # Dispatche les tâches autorisées (jamais exposées au LLM)
    ...

host = ActivityAgentServerHost(
    routes=[Route("/invocations", handle_invocations, methods=["POST"])]
)
app = host.agent_app
# Enregistrer @app.activity("message"), @app.activity("invoke"), etc.
host.run()  # Écoute par défaut sur le port 8088
```

Points clés vérifiés :

- **Endpoints exposés** `[PROUVÉ]` `[DOCUMENTÉ]` :
  - `POST /activity/messages` (et non `/api/messages` des anciens bots aiohttp) pour le protocole `activity` v2.0.0 ; Foundry transmet les en-têtes `x-agent-session-id`, `x-agent-user-id` et `x-agent-foundry-call-id`.
  - `POST /invocations` pour le protocole `invocations` v1.0.0.
- **Double enveloppe JSON sur `/invocations`** `[PROUVÉ]` : accepter aussi bien `{"task": "..."}` (appel CLI/REST direct) que `{"input": {"task": "..."}}` (enveloppe envoyée par une Foundry Routine).
- **Séparation stricte des usages de `/invocations`** `[PROUVÉ]` : y placer uniquement des tâches opérationnelles non exposées au modèle (sondes `status` / `model_probe` / `knowledge_probe`, balayage proactif planifié, réinitialisation d'environnement de démo, évaluation automatisée, pont authentifié par identité managée + HMAC-SHA256).
- **Déclaration dans `azure.yaml`** `[PROUVÉ]` : déclarer les deux protocoles à la fois dans `config.container.protocols` (`activity` `2.0.0`, `invocations` `1.0.0`) **et** dans `config.agentEndpoint.protocols` (`[activity, invocations]`).

## Variables injectées par Foundry : ne jamais les déclarer

Ne **jamais** déclarer les variables réservées suivantes dans `environmentVariables` de `azure.yaml`, sous peine d'un échec immédiat au déploiement (`400 invalid_payload` : *is reserved for platform use*) `[PROUVÉ]` :

- `FOUNDRY_*` (dont `FOUNDRY_HOSTING_ENVIRONMENT`, `FOUNDRY_PROJECT_ENDPOINT`, `FOUNDRY_AGENT_NAME`, `FOUNDRY_AGENT_VERSION`, `FOUNDRY_AGENT_SESSION_ID`) ;
- `AGENT_*` ;
- `APPLICATIONINSIGHTS_CONNECTION_STRING`.

Pour les secrets applicatifs (ex. clé HMAC d'un pont), éviter les variables en clair dans la définition de l'agent en production (lisibles par quiconque a un accès en lecture à la définition) et lire depuis Key Vault via l'identité managée de l'agent `[PROUVÉ]`.

## Identité utilisateur vérifiée en Activity natif

Derrière Azure Bot Service, un hosted agent publié vers Teams n'a **ni SSO intégré ni passthrough `UserEntraToken`** (`Connection resolution failed … Bad request`) `[PROUVÉ]`.

Règles d'authentification vérifiées `[PROUVÉ]` :

1. Extraire `(tenant_id, object_id)` exclusivement depuis l'enveloppe Activity vérifiée (`conversation.tenant_id` ou `channel_data["tenant"]["id"]`, et `from_property.aad_object_id`) — jamais depuis le texte, une sortie LLM ou `activity.value`.
2. En hébergement (`FOUNDRY_HOSTING_ENVIRONMENT` présent), vérifier le contexte de requête Foundry via `get_request_context()` (`azure.ai.agentserver.core`) :
   - exiger `ctx.call_id` ;
   - **ne jamais confondre `ctx.user_id` avec un OID Entra** : `ctx.user_id` est une clé de partition opaque fournie par Foundry ;
   - comparer `ctx.original_subject` (`idtype == "user"`, `oid`, `tid`) à l'expéditeur de l'Activity.
3. **Cas particulier de la publication `Tenant` (`BotServiceTenant`)** `[PROUVÉ]` : Foundry peut ne pas renseigner `ctx.original_subject` comme sujet `user` ; prévoir un opt-in explicite (ex. `TEAMS_TENANT_AUTH=1`) qui accepte l'identité authentifiée par Bot Service tout en imposant `identity.tenant_id == EXPECTED_TENANT_ID`.

## Pièges du SDK M365 Agents (`microsoft-agents-activity` 1.9.x)

- **Validation Pydantic stricte de `Activity`** `[PROUVÉ]` : passer `attachments=None` lève `ValidationError: attachments Input should be a valid list`. Construire le dictionnaire d'arguments dynamiquement en omettant `attachments` et `text` lorsqu'ils sont vides.
- **Indicateur de frappe (`typing`)** `[PROUVÉ]` : envoyer `Activity(type=ActivityTypes.typing)`, jamais un dictionnaire brut `{"type": "typing"}`.
- **Actions de cartes adaptatives** `[PROUVÉ]` :
  - `Action.Submit` arrive comme activité `message` avec `activity.value`. Certains messages tapés par l'utilisateur conservent un `activity.value` résiduel (`{}` ou état de carte) : ne router en action de carte que si `isinstance(data.get("action"), str) and data["action"]`.
  - `Action.Execute` arrive comme activité `invoke` avec `name == "adaptiveCard/action"` (`value.action.data` / `value.action.verb`) et **doit** retourner `Activity(type=ActivityTypes.invoke_response, value=InvokeResponse(status=200, body={}))` ; sans cette réponse, Teams affiche une erreur générique sur la carte.
- **Événements d'installation en double** `[PROUVÉ]` : Teams émet à la fois `installationUpdate` (`action == "add"`) et `conversationUpdate` (`membersAdded` contenant l'ID du bot), parfois sur deux sessions conteneurs distinctes en parallèle. Dédupliquer via un verrou/clé partagée avec TTL (voir [`proactive-and-shared-state.md`](proactive-and-shared-state.md)).

## Streaming Teams 1:1 et piège de duplication

En Activity natif, le streaming vers Teams 1:1 utilise `context.streaming_response` `[PROUVÉ]` `[DOCUMENTÉ]` :

- `queue_informative_update("Recherche en cours...")` puis `queue_text_chunk(delta)` sont **synchrones** ; terminer par `await stream.end_stream()` (le SDK gère la cadence ~1 req/s ; cartes adaptatives envoyées seulement dans le message final ; durée max 10 min ; pas de citations natives Foundry → afficher les liens sources en Markdown ou carte adaptative).
- **Piège de duplication Agent Framework** `[PROUVÉ]` : `agent.run(..., stream=True)` émet les deltas token par token **puis** un dernier `AgentResponseUpdate` contenant tout le texte accumulé. Sans filtre, toute réponse streamée dans Teams est dupliquée.

```python
async def dedupe_stream(chunks):
    acc = ""
    async for chunk in chunks:
        if acc and chunk.startswith(acc):
            chunk = chunk[len(acc):]
        elif len(chunk) >= 12 and (acc.endswith(chunk) or chunk in acc):
            continue
        if chunk:
            acc += chunk
            yield chunk
```

- **Repli hors 1:1** `[PROUVÉ]` : si le canal ne supporte pas le streaming ou si `end_stream()` échoue, basculer automatiquement sur un envoi standard `await context.send_activity(...)` pour ne pas perdre la réponse.

## Sources

- *Native Activity protocol for Microsoft Foundry hosted agents* : https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/native-activity-adapter (vérifié 2026-12)
- *Azure AI Agent Server Activity client library for Python* : https://learn.microsoft.com/en-us/python/api/overview/azure/ai-agentserver-activity-readme?view=azure-python (vérifié 2026-12)
