# Développement local et tests avant `azd deploy`

Déployer une image conteneur sur Foundry prend plusieurs minutes et crée une nouvelle version d'agent. Une pyramide de tests locaux permet de valider 95 % du comportement (routage Activity, cartes, permissions, streaming, `/invocations`) **sans ressource Azure payante et sans publication Teams** `[PROUVÉ]`.

## Pyramide de test locale en 5 niveaux

| Niveau | Outil / commande | Ce que cela valide |
| --- | --- | --- |
| 1. Unitaire & contrat | `pytest` (mode modèle `scripted` + stockage mémoire) | Logique métier, garde-fous d'identité, schémas de cartes, déduplication stream `[PROUVÉ]` |
| 2. API métier bouchonnée | Serveur FastAPI local (`uvicorn ... --port 8080`) ou transport ASGI in-process | Filtrage par utilisateur, rôles, erreurs 401/403/409, absence de fuite de champs internes `[PROUVÉ]` |
| 3. CLI interactive | `python -m <pkg>.cli --user <alias>` | Parcours conversationnel multi-tours complet sans couche HTTP Activity `[PROUVÉ]` |
| 4. Hôte Activity local | `python -m <pkg>.hosting.server` (port `8088`) + `POST /activity/messages` (`expectReplies`) | Sérialisation Pydantic `Activity`, handlers M365 SDK, `/invocations` `[PROUVÉ]` |
| 5. Émulation de canal | Microsoft 365 Agents Playground ou `azd ai agent run` | Rendu réel des cartes adaptatives, streaming visuel, actions `Action.Submit`/`Action.Execute` `[DOCUMENTÉ]` |

## Tester l'hôte Activity en HTTP direct (`expectReplies`)

Sans Bot Service ni tunnel réseau, le serveur local sur `http://localhost:8088` répond de manière synchrone dès que le corps de la requête inclut `"deliveryMode": "expectReplies"` `[PROUVÉ]` :

```powershell
# Terminal 1 : lancer l'hôte Activity en local (MemoryStorage, auth anonyme)
pip install -e ".[hosted]"
python -m mon_agent.hosting.server

# Terminal 2 : tester un tour Activity synchrone
$body = @{
  type = 'message'
  id = 'local-1'
  channelId = 'msteams'
  deliveryMode = 'expectReplies'
  from = @{ id = 'u1'; name = 'Test User'; aadObjectId = '00000000-0000-0000-0000-000000000001' }
  recipient = @{ id = 'bot'; name = 'Mon Agent' }
  conversation = @{ id = 'conv-1'; conversationType = 'personal'; tenantId = '00000000-0000-0000-0000-000000000002' }
  text = 'bonjour'
} | ConvertTo-Json -Depth 5

Invoke-RestMethod -Method Post -Uri 'http://localhost:8088/activity/messages' `
  -ContentType 'application/json' -Body $body
```

Pour tester `/invocations` en local en parallèle `[PROUVÉ]` :

```powershell
Invoke-RestMethod -Method Post -Uri 'http://localhost:8088/invocations' `
  -ContentType 'application/json' -Body '{"task":"status"}'
```

## Lancer avec `azd ai agent run` et Microsoft 365 Agents Playground

L'extension `azure.ai.agents` d'`azd` permet d'exécuter l'agent localement avec les variables déjà enregistrées dans l'environnement `azd` actif (`.azure/<env>/.env`, ignoré par git) `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/run-hosted-agent-locally, vérifié 2026-12) :

```powershell
azd ai agent run
# Surcharge ponctuelle de la commande de démarrage :
azd ai agent run --start-command "python -m mon_agent.hosting.server"
# Test d'une tâche /invocations contre localhost:8088 :
azd ai agent invoke --local --protocol invocations '{"task":"status"}'
```

- Par défaut, `azd ai agent run` démarre le serveur sur `localhost:8088` et ouvre le **Microsoft 365 Agents Playground** ; renseigner l'URL `http://localhost:8088/activity/messages` pour tester les messages, cartes et événements Activity `[DOCUMENTÉ]` (vérifié 2026-12).
- Prérequis Playground : Node.js installé sur le poste de développement `[DOCUMENTÉ]`.
- Les variables sensibles (`.env` ou `azd env set`) doivent être référencées dans la section `env` / `environmentVariables` du service dans `azure.yaml` pour être injectées en local `[DOCUMENTÉ]`.

## Modèle déterministe vs modèle Foundry en local

- **Mode `scripted` (recommandé pour CI et tests rapides)** `[PROUVÉ]` : remplacer l'appel LLM par un orchestrateur déterministe piloté par règles/fixtures ; exécution < 2 s, zéro coût, reproductibilité totale.
- **Mode `foundry` en local** `[PROUVÉ]` : définir `FOUNDRY_PROJECT_ENDPOINT` (ou `MODEL_ENDPOINT`) et `MODEL_DEPLOYMENT_NAME`, puis s'authentifier via `az login` (`DefaultAzureCredential`). Tester ainsi le prompt système, les appels d'outils et `dedupe_stream` avant de pousser l'image conteneur.

## Pièges locaux vécus et bonnes pratiques

1. **Filtre `EXPECTED_TENANT_ID` trop strict en local** `[PROUVÉ]` : si `EXPECTED_TENANT_ID` est défini dans `.env`, toute Activity de test qui omet `conversation.tenantId` ou `channelData.tenant.id` (ex. charge minimale ou Web Chat) est rejetée. Laisser `EXPECTED_TENANT_ID` vide en local ou l'aligner explicitement dans la charge de test.
2. **Garde `FOUNDRY_HOSTING_ENVIRONMENT`** `[PROUVÉ]` : en local, `FOUNDRY_HOSTING_ENVIRONMENT` est absente et `get_request_context()` ne contient pas d'en-têtes Foundry. Le contrôle d'enveloppe hébergée (`hosted_activity`) ne doit s'activer que lorsque `FOUNDRY_HOSTING_ENVIRONMENT` est défini ; sinon tout trafic local est bloqué.
3. **Isolation des dépendances `.[hosted]`** `[PROUVÉ]` : garder les imports `microsoft_agents`, `azure.ai.agentserver` et `agent_framework` paresseux (ou isolés dans les modules `hosting/` et `af_orchestrator.py`) et protéger les tests hôtes par `pytest.importorskip(...)`. Ainsi la suite métier tourne même dans un `.venv` léger sans les SDK hébergement.
4. **Bouchon API embarqué : préférer `httpx.ASGITransport` à un port TCP** `[PROUVÉ]` : si le conteneur embarque une API de démonstration FastAPI, l'appeler en mémoire via `httpx.AsyncClient(transport=httpx.ASGITransport(app=...))` (ou sinon écouter strictement sur `127.0.0.1`) :
   - évite d'ouvrir un port réseau acceptant des en-têtes d'identité simulés (`X-User-Object-Id`) ;
   - conserve le `RequestContext` asynchrone Foundry du tour courant lors des appels internes à `FoundryStorage`.
5. **Différence `MemoryStorage` vs `FoundryStorage`** `[PROUVÉ]` : en local, `ActivityAgentServerHost` instancie `MemoryStorage` par défaut (aucun conflit ETag HTTP 409, état unique en RAM). Toujours écrire un test unitaire qui simule un conflit 409 (`FoundryStorageConflictError`) et un test avec deux instances partageant le même adaptateur de stockage avant de déployer.
6. **Checklist minimale avant `azd deploy`** `[PROUVÉ]` :
   - suite `pytest` verte (dont tests de sérialisation `Activity` sans `attachments=None` et `invoke_response` sur `Action.Execute`) ;
   - build Docker local vérifié si le `Dockerfile` ou les dépendances ont changé (`docker build .`) ;
   - aucune variable `FOUNDRY_*`, `AGENT_*` ou `APPLICATIONINSIGHTS_CONNECTION_STRING` dans `azure.yaml`.

## Sources

- *Run a hosted agent locally with the Azure Developer CLI* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/run-hosted-agent-locally (vérifié 2026-12)
- *Create and Deploy a Custom Engine Agent with Microsoft 365 Agents SDK* : https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/create-deploy-agents-sdk (vérifié 2026-12)
