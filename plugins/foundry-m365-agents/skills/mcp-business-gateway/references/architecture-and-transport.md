# Architecture et transport de la passerelle MCP sur ACA

## 1. Pourquoi une passerelle MCP dédiée sur Azure Container Apps (ADR-006)

Plutôt que de laisser un agent hébergé appeler directement une API métier hétérogène ou d'exposer le serveur métier dans une toolbox Foundry, un microservice MCP dédié sur **Azure Container Apps (ACA)** joue le rôle de **façade unique de sécurité et de contrat** (`[PROUVÉ]` ADR-006) :

- **Mutualisation multi-canaux** : un seul service sert à la fois l'agent hébergé Teams/Foundry (outils préfixés par domaine, ex. `itsm_*`, appelés par le code applicatif) et l'agent déclaratif Microsoft 365 Copilot (outils interactifs + widget MCP App, appelés avec le jeton délégué de l'utilisateur) (`[PROUVÉ]`).
- **Indépendance vis-à-vis des limites des toolboxes Foundry** : une toolbox Foundry sur un agent hébergé publié dans Teams ne propage pas l'identité de l'utilisateur Teams, et certains scénarios en VNet exigent un capability host projet (`[PROUVÉ]` / `[DOCUMENTÉ]`). La passerelle ACA reçoit directement les appels HTTP depuis `snet-agent` via le VNet.
- **Périmètre réseau réduit** : seule la passerelle dans `snet-aca` dispose de la règle pare-feu vers le système métier sur site (TCP 443) et des droits RBAC sur le stockage d'état et les secrets Key Vault ; l'agent hébergé n'a aucun secret métier (`[PROUVÉ]` / `[DÉDUIT]`).

## 2. Transport MCP : Streamable HTTP sans état (`stateless_http`)

La passerelle expose un unique point d'entrée `/mcp` via **FastMCP** configuré en **Streamable HTTP sans état** (`[PROUVÉ]`) :

- `stateless_http=True`, `json_response=True` : chaque requête JSON-RPC (`tools/list`, `tools/call`) est autonome en HTTP POST avec réponse JSON directe, sans affinité de session SSE complexe à travers les proxys d'entreprise.
- `enable_dns_rebinding_protection=False` dans la configuration FastMCP : requis derrière l'ingress ACA dont l'en-tête `Host` reflète le nom de domaine ACA (ou le domaine personnalisé interne), sinon FastMCP rejette les appels (`[PROUVÉ]`).
- **Route de santé non authentifiée** : exposer `GET /healthz` séparément de `/mcp` pour les sondes ACA et la sonde réseau `job-netprobe` (`[PROUVÉ]`).
- **CORS pour le widget M365 Copilot** : si la passerelle sert aussi des ressources UI (`ui://...`) pour un agent déclaratif Copilot, limiter CORS à l'origine déterministe du moteur de rendu :
  `https://<sha256(mcp_hostname)>.widget-renderer.usercontent.microsoft.com` (`[PROUVÉ]` / `[DOCUMENTÉ]`).

## 3. Filtrage des outils par type d'appelant (`GatewayMCP`)

La sous-classe `GatewayMCP(FastMCP)` surcharge `list_tools()` pour ne montrer à chaque appelant que sa surface autorisée (`[PROUVÉ]`) :

| Type de jeton vérifié (`caller.kind`) | Outils visibles dans `tools/list` et exécutables | Consommateur |
| --- | --- | --- |
| `agent` (jeton applicatif de l'identité d'agent Foundry) | Uniquement les outils métier techniques (`itsm_*` : lecture/écriture structurée, `itsm_reset` en démo) | Code Python de l'agent hébergé (jamais exposés bruts au LLM) |
| `user` (jeton délégué Entra avec scope métier, ex. `Tickets.Self`) | Uniquement les outils interactifs Copilot et les vues widget | Agent déclaratif M365 Copilot |

Tout appel `tools/call` vers un outil hors périmètre du type d'appelant est refusé côté serveur même si l'appelant devine le nom de l'outil (`[PROUVÉ]`).

## 4. Client JSON-RPC minimal côté agent vs `MCPStreamableHTTPTool`

Dans le code de l'agent hébergé, utiliser un **client JSON-RPC HTTP léger** (`McpItsmClient`) plutôt que l'outil MCP natif du SDK (`MCPStreamableHTTPTool`) (`[PROUVÉ]` ADR-006) :

### Trois raisons vérifiées (`[PROUVÉ]`)
1. **Contrôle de l'exposition LLM** : `MCPStreamableHTTPTool` expose les outils MCP bruts directement au modèle de langage ; dans une architecture à approbations explicites et filtrage métier, le code de l'agent doit garder la maîtrise des appels et des cartes de confirmation.
2. **Signature HMAC par requête et par utilisateur** : chaque requête HTTP doit porter un en-tête signé sur le condensat SHA-256 du corps JSON-RPC exact et l'`oid` vérifié du tour Teams ; un client dédié calcule cette signature juste avant l'envoi.
3. **Conflit de dépendances Python** : `MCPStreamableHTTPTool` dans le framework d'agent exige `mcp>=2.2`, qui entre en conflit avec la version du SDK FastMCP serveur dans le même environnement de test/mono-dépôt.

### Pattern adaptateur `AsyncBaseTransport` (`[PROUVÉ]`)

Pour conserver un code métier d'agent propre et testable contre une API REST ou un bouchon HTTP :
- Implémenter un adaptateur `httpx.AsyncBaseTransport` (ex. `McpItsmTransport`) qui traduit les routes REST du contrat interne (`/api/tickets`, `/api/tickets/{id}/comments`, etc.) en appels `tools/call` nommés (`itsm_list_tickets`, `itsm_add_comment`, etc.) via `McpItsmClient`.
- Désactiver explicitement les comportements HTTP implicites : `trust_env=False` (ignore les proxys d'environnement inattendus) et `follow_redirects=False` (évite toute fuite du jeton Bearer ou de l'en-tête HMAC sur redirection) (`[PROUVÉ]`).

### Stratégie de retries bornés (`[PROUVÉ]`)

| Nature de l'appel | Politique de retry | Exigence sur la signature |
| --- | --- | --- |
| **Lectures** (`GET` / outils de consultation) | Jusqu'à **3 tentatives** (backoff `0,4 s`, `1,2 s`) sur erreur réseau ou HTTP `502`/`503`/`504` | Recalculer un en-tête signé **neuf (nouveau `nonce` et `ts`)** à chaque tentative pour ne pas déclencher l'anti-rejeu ! |
| **Écritures** (`POST`/`PATCH`/`PUT`) | Retry **uniquement** sur échec de connexion/pool (`ConnectError` / `PoolTimeout`) **avant** que la requête ne parte ; **jamais** sur timeout de lecture ou 5xx | Combiner avec une clé `Idempotency-Key` stable côté passerelle |

## 5. Paramétrage Azure Container Apps critique (`[PROUVÉ]`)

- **Ingress en environnement interne** : sur un environnement ACA avec `vnetConfiguration.internal: true`, la Container App doit avoir **`ingress.external: true`**. La valeur `false` restreint la joignabilité aux conteneurs du *même* environnement ACA et bloque `snet-agent` (`[PROUVÉ]`).
- **Réplicas (`minReplicas: 1`, `maxReplicas: 1`)** :
  - `minReplicas: 1` élimine le cold start ACA dans la latence perçue par Teams/Copilot (~15 s de seuil avant le message d'attente Copilot) (`[PROUVÉ]`).
  - `maxReplicas: 1` est **obligatoire** tant que le cache anti-rejeu des nonces HMAC est en mémoire (`[PROUVÉ]` / `[DÉDUIT]`). Pour monter à `N` réplicas, externaliser le cache de nonces (ex. Azure Managed Redis avec TTL `2 × MAX_SKEW`).
- **Secrets via Key Vault + Managed Identity** : référencer la clé HMAC et les secrets d'intégration depuis Key Vault via l'identité managée de la Container App (`Key Vault Secrets User`), jamais en variable d'environnement en clair dans le template Bicep (`[PROUVÉ]`).
