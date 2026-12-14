# Notifications proactives Teams 1:1 et état partagé multi-conteneurs

Dans un hosted agent Foundry, **chaque session (chaque utilisateur Teams, chaque exécution de routine `/invocations`, chaque appel de pont) s'exécute dans son propre conteneur isolé**, détruit après inactivité `[PROUVÉ]` `[DOCUMENTÉ]`. Toute architecture reposant sur la mémoire RAM pour partager un dossier, un brouillon ou une référence de conversation diverge en production.

## État partagé entre conteneurs (`FoundryStorage`)

Sans paramètre `storage` explicite, `ActivityAgentServerHost` injecte **`FoundryStorage`** en hébergement (`FOUNDRY_HOSTING_ENVIRONMENT` présent) et `MemoryStorage` en local `[PROUVÉ]` `[DOCUMENTÉ]`.

Règles pratiques vérifiées `[PROUVÉ]` :

1. **Récupérer le stockage de l'hôte** :
   ```python
   storage = (
       getattr(getattr(host.agent_app, "options", None), "storage", None)
       or getattr(host.agent_app, "_storage", None)
   )
   ```
2. **Clés partagées inter-sessions vs isolées par utilisateur** : dans `FoundryStorage`, les clés qui ne correspondent pas aux motifs `/users/` ni `^auth:_SignInState:` sont stockées avec **`user_isolation=False`**, donc visibles par toutes les sessions de l'agent (y compris la routine `/invocations` et les autres personas Teams).
3. **Interface `StoreItem` (`microsoft-agents-hosting-core` 1.9.x)** : envelopper chaque dictionnaire JSON dans une classe héritant de `StoreItem` (`store_item_to_json()` / `from_json_to_store_item()`) et lire par `await storage.read([key], target_cls=JsonStoreItem)`.
4. **Conflits d'écriture concurrente HTTP `409`** (`FoundryStorageConflictError`) : Teams peut déclencher simultanément `installationUpdate`, `conversationUpdate` (`membersAdded`) et un premier `message`, provoquant des `PUT` concurrents sur la même clé. Implémenter un retry avec backoff court (ex. 4 tentatives, `0.15 * (attempt + 1)` s) sur `type(exc).__name__ == "FoundryStorageConflictError"` ou `status_code == 409`.
5. **Stockage externe pour les données métier** `[DÉDUIT]` `[PROUVÉ]` : réserver `FoundryStorage` à l'état conversationnel léger (références proactives, marqueurs d'accueil, historique court borné avec TTL, jetons de brouillon). Pour un état métier structuré ou partagé avec d'autres services (passerelle MCP, API), externaliser vers Azure Blob Storage, Cosmos DB ou l'API métier.

## Déduplication de l'accueil à l'installation

À l'ajout d'une application Teams, le canal envoie **à la fois** `installationUpdate` (`action == "add"`) **et** `conversationUpdate` (`membersAdded` contenant le bot), parfois routés sur deux sessions conteneurs en parallèle `[PROUVÉ]`.

Protection éprouvée à deux niveaux `[PROUVÉ]` :

- **Verrou mémoire + TTL court** par `aadObjectId` dans le processus courant ;
- **Clé partagée idempotente** dans `FoundryStorage` via `set_if_absent(f"install-screen:{oid}:{bucket}")` (fenêtre temporelle de quelques secondes) et marqueur persistant `welcome:{oid}` pour ne jamais répéter un accueil déjà livré ;
- **Exclusion explicite du canal Copilot** (`channelId == "msteams:COPILOT"`) : retourner immédiatement sans envoyer de message d'accueil.

## Notifications proactives 1:1 Teams

Les notifications proactives permettent d'écrire à un utilisateur dans son chat personnel Teams sans qu'il relance le bot (changement d'état de dossier, alerte critique, validation croisée entre personas) `[PROUVÉ]`.

### 1. Capture de la `ConversationReference`

- L'utilisateur doit avoir installé l'application ou envoyé au moins un message en Teams 1:1 (`channelId == "msteams"` et `conversationType == "personal"`) `[PROUVÉ]`.
- Extraire la référence avec `activity.get_conversation_reference().model_dump(by_alias=True, exclude_none=True)` et la persister sous `conversation:{oid}` (+ un index `proactive:index` listant les OID connus) `[PROUVÉ]`.
- **Ne jamais capturer ni écraser** cette référence depuis un fil Copilot (`msteams:COPILOT`) `[PROUVÉ]`.

### 2. Envoi proactif via l'adaptateur de l'hôte

Points de câblage vérifiés sur `ActivityAgentServerHost` `[PROUVÉ]` :

- Récupérer le `bot_app_id` depuis `(host.connection_config or {}).get("CONNECTIONS__SERVICE_CONNECTION__SETTINGS__CLIENTID")` (ou la variable d'environnement homologue).
- **Retirer `activityId`** de la référence avant `ConversationReference.model_validate(ref).get_continuation_activity()` : sinon Bot Service tente de répondre à une ancienne activité au lieu de poster un nouveau message.
- Exécuter `await host.adapter.continue_conversation(bot_app_id, continuation, callback)` où `callback` appelle `await turn_context.send_activity(...)`.

### 3. Récupération automatique sur `ConversationNotFound`

Si le chat personnel a été recréé (réinstallation de l'application Teams), `continue_conversation` échoue avec `ConversationNotFound` `[PROUVÉ]`.

Remède éprouvé `[PROUVÉ]` :

1. Intercepter l'exception contenant `ConversationNotFound`.
2. Recréer la conversation 1:1 via `host.adapter.create_conversation(...)` avec `ConversationParameters(is_group=False, bot=..., members=[user], tenant_id=tenant, channel_data={"tenant": {"id": tenant}})`.
3. Mettre à jour `ref["conversation"]` avec le nouvel identifiant retourné, le sauvegarder dans `FoundryStorage`, puis envoyer le message dans la nouvelle conversation.

```python
async def send_proactive(host, bot_app_id: str, ref: dict, activity, save_ref):
    clean = {k: v for k, v in ref.items() if k != "activityId"}
    continuation = ConversationReference.model_validate(clean).get_continuation_activity()
    try:
        await host.adapter.continue_conversation(
            bot_app_id, continuation, lambda ctx: ctx.send_activity(activity)
        )
    except Exception as exc:
        if "ConversationNotFound" not in str(exc):
            raise
        tenant = (ref.get("conversation") or {}).get("tenantId") or ""
        params = ConversationParameters(
            is_group=False,
            bot=ChannelAccount.model_validate(ref["bot"]),
            members=[ChannelAccount.model_validate(ref["user"])],
            tenant_id=tenant,
            channel_data={"tenant": {"id": tenant}},
        )
        async def _recreated(ctx):
            updated = dict(ref)
            updated["conversation"] = ctx.activity.conversation.model_dump(by_alias=True, exclude_none=True)
            await save_ref(updated)
            await ctx.send_activity(activity)
        await host.adapter.create_conversation(
            bot_app_id, ref.get("channelId", "msteams"), ref["serviceUrl"], "", params, _recreated
        )
```

## Architecture hybride : poussée quasi-instantanée + routine de balayage

Une routine Foundry a une cadence minimale de **5 minutes** `[PROUVÉ]`. Pour une expérience réactive sans perdre la résilience :

1. **Poussée quasi-instantanée après mutation** `[PROUVÉ]` : à chaque action qui modifie un dossier (clic carte adaptative, appel d'outil LLM ou appel pont `/invocations`), déclencher immédiatement l'évaluation du delta et l'envoi proactif. **Attendre la fin des envois (`drain()`) avant de clore la réponse HTTP** du tour ou de l'invocation, car un conteneur hébergé peut être suspendu juste après la réponse.
2. **Routine périodique comme filet de sécurité** `[PROUVÉ]` : une Foundry Routine appelle périodiquement `POST /invocations` (`{"task": "sweep"}`) pour détecter les changements hors-bande ou les retards liés au temps.
3. **Idempotence par empreinte d'état** `[PROUVÉ]` : comparer l'état public courant à un hash (ex. SHA-256) stocké sous `notified:{oid}` et n'écrire le nouveau hash **qu'après succès confirmé de l'envoi**. En cas de plusieurs changements entre deux passages, un seul message synthétique est émis ; sans changement, aucun doublon.
4. **Réinitialisation propre (démo / tests)** `[PROUVÉ]` : effacer les marqueurs `notified:{oid}`, `welcome:{oid}` et les historiques `history:{oid}`, tout en **conservant** `conversation:{oid}` et `proactive:index` afin de rejouer un scénario sans réinstaller l'application Teams.

## Sources

- *Native Activity protocol for Microsoft Foundry hosted agents* : https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/native-activity-adapter (vérifié 2026-12)
- *Azure AI Agent Server Activity client library for Python* : https://learn.microsoft.com/en-us/python/api/overview/azure/ai-agentserver-activity-readme?view=azure-python (vérifié 2026-12)
