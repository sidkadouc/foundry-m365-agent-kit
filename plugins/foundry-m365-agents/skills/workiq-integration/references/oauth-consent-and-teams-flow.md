# OAuth délégué, passthrough, PKCE direct et flux « Autoriser » dans Teams

Dans un agent hébergé Microsoft Foundry publié sur Teams et Microsoft 365 Copilot (`BotServiceRbac`), obtenir un jeton délégué utilisateur pour Work IQ et Agent 365 Tools est le point le plus piégeux de l'intégration. Voici les trois mécanismes comparés sur le terrain et les parades éprouvées.

## Comparaison des trois modes d'authentification déléguée

| Mécanisme | Fonctionne en `azd invoke` / portail Foundry ? | Fonctionne dans Teams / M365 Copilot ? | Fonctionne en projet Foundry privé (VNet) ? | Verdict |
| --- | --- | --- | --- | --- |
| **Toolbox Foundry `UserEntraToken`** (passthrough) | ✅ Oui (jeton de l'appelant CLI/portail) `[PROUVÉ]` | ❌ **Échoue** derrière Bot Service (`Connection resolution failed … getuseraccesstoken`) `[PROUVÉ]` (checkpoint 188) | ❌ Toolboxes Work IQ non supportées en isolé `[DOCUMENTÉ]` | Garder uniquement en **second choix** hors Teams |
| **Toolbox Foundry `OAuth2`** (app Entra dédiée) | ✅ Oui (après consentement) `[PROUVÉ]` | ✅ **Oui** (carte « Autoriser » au 1er usage) `[PROUVÉ]` (checkpoint 188) | ❌ Toolboxes Work IQ non supportées en isolé `[DOCUMENTÉ]` | **Recommandé en POC / projet public** (en 1er dans la liste d'endpoints) |
| **Mode direct PKCE** (`workiq_auth.py` + `workiq_login.py`) | ⚠️ Nécessite un OID utilisateur dans le contexte d'exécution `[PROUVÉ]` | ✅ **Oui** (code + PKCE S256 via `/workiq/login`) `[PROUVÉ]` (POC `docs/architecture.md`) | ✅ **Oui** (seule voie en VNet ; page login joignable via VPN ou entrée HTTPS) `[PROUVÉ]` | **Obligatoire en mode entreprise VNet** ; optionnel en public |

### Pourquoi l'OAuthCard classique Bot Framework ne fonctionne pas ici

Une connexion OAuth sur Azure Bot Service (`OAuthCard`, SSO Bot Framework) exige que le code du bot s'authentifie auprès du service de jetons avec l'identité de l'application du bot. Dans un **agent hébergé Foundry**, le conteneur ne reçoit que des jetons de son **identité d'agent** via le service de jetons de l'hébergement et ne détient jamais le secret de l'app du bot `[DOCUMENTÉ]` `[PROUVÉ]` (POC `docs/architecture.md`, checkpoint 65). Ne jamais tenter de contourner ce manque avec un jeton applicatif, un jeton CLI d'admin ou un OID lu dans une carte Adaptive Card.

## Mode 1 : Toolbox Foundry OAuth2 déléguée (projet public)

### Configuration ARM vérifiée (`api-version=2025-06-01`)

```json
{
  "properties": {
    "category": "RemoteTool",
    "authType": "OAuth2",
    "target": "https://workiq.svc.cloud.microsoft/mcp",
    "authorizationUrl": "https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/authorize",
    "tokenUrl": "https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/token",
    "refreshUrl": "https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/token",
    "scopes": ["api://workiq.svc.cloud.microsoft/WorkIQAgent.Ask", "offline_access"],
    "credentials": { "clientId": "<client-id>", "clientSecret": "<secret>" }
  }
}
```

- L'appel `PUT .../connections/<name>` retourne `properties.redirectUrl` (de la forme `https://global.consent.azure-apim.net/redirect/<id>` ou `*.consent.azure-apihub.net`). **Ajouter chaque `redirectUrl` à l'application Entra (plateforme Web)** — une connexion oubliée fait boucler la carte « Autoriser » `[PROUVÉ]` (POC `setup_workiq.py`, `docs/deploiement.md`).
- Créer la version de toolbox (`POST {projectEndpoint}/toolboxes/{name}/versions?api-version=v1`) puis **promouvoir la version par défaut** (`PATCH {projectEndpoint}/toolboxes/{name}?api-version=v1`, `{"default_version": version}`) `[PROUVÉ]` (POC `setup_workiq.py`).
- L'agent appelle la toolbox avec un jeton d'identité managée pour `https://ai.azure.com/.default` **et** les en-têtes plateforme du contexte d'appel (`get_request_context().platform_headers()`). Sans `call_id` (ex. routine planifiée), aucune délégation utilisateur n'est possible : lever `no_call_context` `[PROUVÉ]` (POC `workiq_scheduling.py`).

### Ordre d'essai et mise en quarantaine du passthrough

Configurer les endpoints séparés par une virgule avec **OAuth en premier, passthrough Entra en second** :
`WORKIQ_TOOLBOX_ENDPOINT="<url-oauth>,<url-entra>"` `[PROUVÉ]` (POC `setup_workiq.py`).

Côté client (`workiq_scheduling.py`) :
1. Essayer le dernier endpoint ayant réussi en premier, puis les autres.
2. Si une erreur JSON-RPC correspond à `Connection resolution failed.*getuseraccesstoken`, marquer cette toolbox comme indisponible pendant 1 heure en mémoire (`skip`) et passer silencieusement à la suivante sans polluer les journaux d'erreur `[PROUVÉ]`.

### Piège vécu du checkpoint 188 : détection de la carte « Autoriser »

La toolbox OAuth Foundry ne renvoie **pas toujours** le marqueur littéral `CONSENT_REQUIRED` : elle peut retourner l'URL de consentement **nue** dans `payload["error"]["message"]` (ou imbriquée dans un JSON d'erreur). Sans détection par regex sur l'hôte, la carte de consentement n'apparaît jamais et l'utilisateur voit un faux message « service indisponible » `[PROUVÉ]` (checkpoint 188).

Regex validée `[PROUVÉ]` (POC `workiq_scheduling.py`) :
```python
CONSENT_URL = re.compile(r'https://[a-z0-9.-]+\.(?:consent\.azure-apihub\.net|azure-apim\.net)/[^\s"\\]+')
```

Quand `WorkIQConsentRequired(url)` est levé :
- Afficher une Adaptive Card contenant un bouton `Action.OpenUrl` (« Autoriser Work IQ » → `url`) et un bouton `Action.Submit` (« Réessayer » portant l'action et la question) `[PROUVÉ]` (POC `workiq_search.py`).
- **Si une écriture** (ex. blocage agenda) a réservé une clé de tentative avant l'appel, **supprimer cette clé** quand le consentement est requis afin que le clic « Réessayer » puisse aboutir `[PROUVÉ]` (checkpoint 188).
- Si l'agent utilise du function calling (Agent Framework), retourner au modèle un message explicite `CONNEXION_REQUISE` lui interdisant d'inventer une réponse, et joindre la carte de consentement `[PROUVÉ]` (POC `workiq_functions.py`).

## Mode 2 : Flux direct OAuth2 + PKCE S256 (VNet ou maîtrise totale)

Séquence validée dans le POC (`workiq_auth.py` + `mcp-server/onboarding_mcp/workiq_login.py` + `workiq_direct.py`) `[PROUVÉ]` :

1. **Émission du lien par l'agent** : si aucun refresh token n'existe pour l'`oid` du tour Teams vérifié, générer un nonce aléatoire (16 octets hex), le stocker (`workiq-pending:{oid}`, TTL 10 min ; réutiliser un nonce récent si plusieurs outils échouent dans le même tour), signer `state = base64url(json{v:1, oid, tid, n, exp}).HMAC-SHA256(subkey_state)` et afficher la carte **Autoriser** pointant vers `https://<fqdn-mcp>/workiq/login?state=...`.
2. **`GET /workiq/login`** (serveur ACA) : vérifier la signature HMAC, le tenant et l'expiration du `state` ; dériver un vérificateur PKCE déterministe `HMAC-SHA256(subkey_pkce, state)` (zéro stockage d'état entre login et callback !) ; rediriger en `302` vers Entra `/oauth2/v2.0/authorize` avec `code_challenge_method=S256` et `scope=<scope> offline_access openid profile`.
3. **`GET /workiq/callback`** (serveur ACA) : revérifier le `state` ; échanger `code` + `code_verifier` + `client_secret` auprès d'Entra ; **vérifier que les claims `oid` et `tid` du jeton correspondent exactement au `state`** (empêche tout jeton croisé si l'utilisateur a plusieurs comptes dans son navigateur : HTTP 403 « Compte différent ») ; chiffrer le `refresh_token` en **AES-GCM** avec `subkey_token` et `oid` en données associées (AAD) ; relayer le blob chiffré à l'agent via l'invocation signée `copilot_bridge`.
4. **Stockage côté agent** : vérifier et **consommer le nonce (usage unique)**, vérifier le déchiffrement, enregistrer le refresh token chiffré dans le stockage Foundry (`workiq-token:{oid}`).
5. **Appels MCP directs** : échanger le refresh token contre un jeton d'accès pour le scope voulu (Work IQ, Calendar ou Mail), le mettre en cache en mémoire jusqu'à `expires_in - 120s` (sous verrou `asyncio.Lock` par `oid`), vérifier `oid`/`tid`, puis appeler `https://workiq.svc.cloud.microsoft/mcp` ou Agent 365 avec `Authorization: Bearer <token>`. Sur `invalid_grant` / `interaction_required` / `consent_required` / `login_required`, effacer le refresh token et redemander la connexion `[PROUVÉ]`.

### Sécurité du flux direct

- **Séparation cryptographique** : dériver trois sous-clés distinctes (`workiq/state`, `workiq/pkce`, `workiq/token`) depuis la clé maître (≥ 32 octets, stockée dans Key Vault en mode entreprise) `[PROUVÉ]`.
- **En-têtes HTTP stricts** sur les pages login/callback : `Cache-Control: no-store`, `Referrer-Policy: no-referrer`, `X-Content-Type-Options: nosniff`, `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'` `[PROUVÉ]` (POC `workiq_login.py`).
- **Réseau privé** : avec un serveur ACA interne (`MCP_INTERNAL_ONLY=true`), `/workiq/login` et `/workiq/callback` ne sont joignables que depuis le réseau d'entreprise (VPN) ou via une entrée HTTPS exposée par le client `[PROUVÉ]` (POC `docs/securite/connectivite.md`).

## Vérification d'identité et reconsentement

- **Défense en profondeur `/me`** : avant d'exploiter des disponibilités ou d'écrire, vérifier que `/me?$select=id` retourné par Work IQ correspond à l'`aadObjectId` de l'activité Teams (sinon lever `identity_mismatch`) `[PROUVÉ]` (POC `workiq_scheduling.py`, `hosting/workiq_calendar.py`).
- **Reconsentement utilisateur** : après avoir retiré un scope inutile (ex. `WorkIQ.Read`/`WorkIQ.Act`) ou remplacé `/.default` par `WorkIQAgent.Ask` sur la connexion OAuth, les utilisateurs doivent reconsentir une fois dans Teams via la carte **Autoriser** `[PROUVÉ]` (POC `docs/deploiement.md`).
- **Note agent déclaratif Copilot** : l'API Teams Developer Portal (`teams.microsoft.com/api/platform/v1.0/oAuthConfigurations`) qui enregistre l'OAuth d'un agent déclaratif n'accepte que le client public M365 Agents Toolkit par code d'appareil (admin) `[PROUVÉ]` (POC `register_copilot_oauth.py`, checkpoint 189).
