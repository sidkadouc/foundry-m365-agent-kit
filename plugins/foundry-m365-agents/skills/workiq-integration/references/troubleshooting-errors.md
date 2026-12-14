# Catalogue des erreurs réelles Work IQ et Agent 365 MCP

Chaque entrée ci-dessous provient directement des traces du labo Work IQ (`results.jsonl`, `billing_results.json`) ou du POC déployé (App Insights, checkpoints 64–66, 188–190). Aucun message n'est inventé.

## 1. Erreurs de permissions et de scopes OAuth

| Statut / Code | Message exact observé | Cause racine | Résolution | Source |
| --- | --- | --- | --- | --- |
| `HTTP 403` (corps vide) sur MCP, REST, A2A | *(corps vide)* | Jeton portant uniquement `WorkIQAgent.Ask.Selected` (permission obsolète) ou `WorkIQSettings.*` | Remplacer par `WorkIQAgent.Ask` seul + consentement admin | `[PROUVÉ]` (labo Work IQ `results.jsonl`) |
| `HTTP 200`, JSON-RPC `-32600` | `"Access forbidden: This tool requires authorization."` | Appel MCP à `ask` ou à un outil d'écriture avec un jeton `WorkIQ.Read` seul | Utiliser `WorkIQAgent.Ask` pour `ask`, ou rester sur `retrieve`/`fetch` si lecture seule | `[PROUVÉ]` (labo Work IQ `results.jsonl`) |
| `HTTP 403` sur REST `/rest/beta/copilot/conversations` | *(corps vide)* | Appel REST avec un jeton `WorkIQ.Read` seul | REST exige `WorkIQAgent.Ask` (ou `WorkIQ.Act`) | `[PROUVÉ]` (labo Work IQ `results.jsonl`) |
| `HTTP 200`, JSON-RPC `-32004` sur A2A | `"Access denied. This operation requires an authorized delegated scope."` | Appel A2A `SendMessage` avec un jeton `WorkIQ.Read` seul | A2A exige `WorkIQAgent.Ask` (ou `WorkIQ.Act`) | `[PROUVÉ]` (labo Work IQ `results.jsonl`) |
| `HTTP 200`, `isError: true`, `statusCode: 403` sur `list_agents` | `"WorkIQ blocked this request because the downstream provider is not enabled for WorkIQ.Read and WorkIQ.Act."` | Modèle `WorkIQ.Read` / `WorkIQ.Act` encore en cours de déploiement côté service | Utiliser `WorkIQAgent.Ask` seul | `[PROUVÉ]` (labo Work IQ `results.jsonl`) |
| `HTTP 200`, `isError: true`, `errorCode: "InternalError"` sur `fetch` / `create_entity` | `"WorkIQ could not complete policy evaluation. Contact support if the problem persists."` | Évaluateur de politique instable avec les jetons `WorkIQ.Read` / `WorkIQ.Act` | Revenir à `WorkIQAgent.Ask` seul (retirer `Read` et `Act` de l'app) | `[PROUVÉ]` (labo Work IQ `results.jsonl`) |
| `HTTP 400 AuthenticationError` | `"Error authenticating with resource"` | Organisation multi-tenant (parent/filiale) : `iss` du jeton ≠ tenant d'origine de l'utilisateur | Enregistrer l'app en `AzureADMultipleOrgs` et authentifier via le tenant d'origine | `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/work-iq/api-overview, vérifié 2026-12) |

## 2. Erreurs de politique tenant et d'écriture

| Statut / Code | Message exact observé | Cause racine | Résolution | Source |
| --- | --- | --- | --- | --- |
| `HTTP 200`, `isError: true`, `statusCode: 403` sur `create_entity` | `"Access denied by WorkIQ policy."` (ou `"Path is not in the policy allowlist"`) | Politique tenant Work IQ `Mutations` = `Disabled` (comportement par défaut sécurisé) | Ne **pas** réessayer automatiquement. Laisser fermé et utiliser Agent 365 Calendar/Mail MCP ou brouillon Outlook | `[PROUVÉ]` (labo Work IQ `results.jsonl`, POC) |
| `HTTP 200`, JSON-RPC `-32003` sur toolbox | `"not permitted by allowed_tools"` | Outil volontairement exclu d'`allowed_tools` (ex. `create_entity`), ou ancienne version de toolbox toujours par défaut | Si voulu : garde-fou normal. Sinon mettre à jour `allowed_tools` et exécuter `PATCH .../toolboxes/{name}` (`default_version`) | `[PROUVÉ]` (session d'intégration, POC `setup_workiq.py`) |
| `HTTP 200`, A2A `TASK_STATE_INPUT_REQUIRED` | `"Confirmation is required to proceed."` (`type: "confirmation_required"`, `actionId: "schedule-events"`) | Work IQ A2A propose une écriture malgré la politique MCP | Côté code client, traiter `confirmation_required` comme un refus/annulation | `[PROUVÉ]` (labo Work IQ `results.jsonl`) |
| `HTTP 200`, JSON-RPC `-32602` sur reprise A2A | `"No action was resumed"` | Format de réponse d'interaction A2A non documenté | Ne pas utiliser A2A pour des écritures confirmées ; utiliser MCP Calendar/Mail d'Agent 365 | `[PROUVÉ]` (labo Work IQ) |
| `DELETE /api/policies/agents/{titleId}` en erreur | `"A non-empty request body is required"` | Bug/contrat de l'API non documentée de politique par agent (le corps est strippé) | Neutraliser par `PUT` avec `capabilities: []` en attendant la GA | `[PROUVÉ]` (labo Work IQ) |

## 3. Erreurs de toolbox Foundry, OAuth Teams et mode direct PKCE

| Statut / Code | Message exact observé | Cause racine | Résolution | Source |
| --- | --- | --- | --- | --- |
| Erreur JSON-RPC toolbox | `"Connection resolution failed … getuseraccesstoken"` / `"Bad request: Service invocation…"` | Toolbox `UserEntraToken` (passthrough) appelée depuis Teams / Bot Service | Mettre la toolbox `OAuth2` en premier dans `WORKIQ_*_ENDPOINT` et ignorer la toolbox passthrough en échec pendant 1 h | `[PROUVÉ]` (checkpoint 188, POC `workiq_scheduling.py`) |
| Erreur JSON-RPC toolbox | `https://global.consent.azure-apim.net/redirect/...` ou `https://...consent.azure-apihub.net/...` (URL nue, sans `CONSENT_REQUIRED`) | Premier appel OAuth de l'utilisateur sans consentement enregistré | Détecter l'URL par regex hôte (`consent.azure-apihub.net` / `azure-apim.net`) et afficher la carte **Autoriser** | `[PROUVÉ]` (checkpoint 188, POC `workiq_scheduling.py`) |
| Carte **Autoriser** revient en boucle après clic | *(aucune erreur serveur ; nouveau lien de consentement)* | `redirectUrl` de la connexion OAuth manquante sur l'app Entra (plateforme Web) | Ajouter toutes les `redirectUrl` retournées par `PUT .../connections/{name}` dans l'app Entra | `[PROUVÉ]` (POC `docs/deploiement.md`) |
| HTTP 400 sur `/workiq/login` ou `/workiq/callback` | `state_expired` / `state_signature` / « Lien expiré » | Lien PKCE vieux de > 10 minutes, altéré, ou clé maître différente entre agent et serveur MCP | Relancer la demande dans Teams ; vérifier que `COPILOT_BRIDGE_KEY` est identique des deux côtés | `[PROUVÉ]` (POC `workiq_login.py`, `workiq_auth.py`) |
| HTTP 403 sur `/workiq/callback` | `workiq_callback_identity_mismatch` / « Compte différent » | Utilisateur connecté dans le navigateur avec un autre compte M365 que celui de Teams | Se connecter avec le même compte professionnel que dans Teams et relancer | `[PROUVÉ]` (POC `workiq_login.py`) |
| HTTP 409 sur `/workiq/callback` | `workiq_token_relay_failed` / « Connexion non enregistrée » | Nonce déjà consommé (double clic/rejeu) ou `copilot_bridge` injoignable | Relancer la demande dans Teams ; vérifier les rôles MI du serveur MCP (`Foundry User` + `Foundry Agent Consumer`) | `[PROUVÉ]` (POC `workiq_login.py`) |
| `HTTP 404` en mode direct MCP | *(session MCP perdue)* | `Mcp-Session-Id` expiré côté serveur Work IQ / Agent 365 | Supprimer la session du cache `(endpoint, oid)`, ré-exécuter `initialize` + `notifications/initialized`, réessayer 1 fois | `[PROUVÉ]` (POC `workiq_direct.py`) |
| `pilot_status` → `workiqDirect: false` | Journal `workiq_direct_disabled` | Variable manquante (`COPILOT_BRIDGE_KEY`, `WORKIQ_CLIENT_ID`, secret client ou `WORKIQ_AUTH_BASE_URL` en `https://`) | Vérifier les variables `azd` / Key Vault et redéployer l'agent | `[PROUVÉ]` (POC `docs/deploiement.md`) |
| `invalid_grant` / `interaction_required` au refresh | Journal `workiq_refresh_failed` | Refresh token expiré, révoqué, ou politique Conditional Access exigeant MFA | Supprimer le token stocké pour cet `oid` et réafficher la carte **Autoriser** | `[PROUVÉ]` (POC `workiq_auth.py`) |
| `HTTP 403` sans erreur de scope (à qualifier) | *(accès refusé par le plan de facturation)* | Utilisateur hors politique Copilot Credits ou plafond mensuel atteint | Vérifier `userBalances/{oid}/serviceBalances/workIQ` (`isConsumptionAllowed`, `accessDecisionReason`) — voir skill `m365-copilot-billing` | `[DOCUMENTÉ]` (FAQ A2A Work IQ, vérifié 2026-12) |

## 4. Erreurs de parsing et d'état applicatif

- **Échec `json.loads()` sur réponse Calendar/Mail MCP** : les serveurs Agent 365 préfixent/suffixent le JSON avec du texte libre (`"Email sent successfully\n{...}\nCorrelationId: ..."`). Utiliser `json.JSONDecoder().raw_decode(text[text.index('{'):])` `[PROUVÉ]` (POC `workiq_scheduling.py`).
- **Principal de service Work IQ introuvable au démarrage** (`Resource ... does not exist`) : normal avant le provisionnement unique par un Global Admin (`az ad sp create --id <workiq-app-id>`) `[PROUVÉ]` (checkpoint 64) `[DOCUMENTÉ]` (vérifié 2026-12).
- **Ancienne version servie dans Teams après fix Work IQ** : les sessions hébergées restent épinglées à la version d'agent de leur création ; fermer les anciennes sessions après chaque `azd deploy` `[PROUVÉ]` (checkpoint 188, POC `docs/deploiement.md`).

## 5. Séquence de diagnostic rapide en incident

Face à un échec Work IQ ou Agent 365 MCP dans Teams, suivre cet ordre pour isoler la couche en moins de 5 minutes `[PROUVÉ]` (POC `docs/deploiement.md`, checkpoint 188) :

1. **Vérifier le mode actif** (ex. sonde `pilot_status`) : `workiqMode` (`toolbox` vs `direct`), présence de `workiqDirect: true` si VNet, et ordre des endpoints (`OAuth` en premier).
2. **Contrôler les journaux structurés** (Application Insights / console conteneur) :
   - `workiq_passthrough_skipped` → attendu dans Teams ; confirmer que l'endpoint OAuth suivant est bien essayé ;
   - `workiq_consent_required` → vérifier que la carte **Autoriser** s'affiche bien dans Teams et que la `redirectUrl` est dans l'app Entra ;
   - `workiq_toolbox_error` / `-32003` → vérifier la version par défaut promue de la toolbox (`PATCH .../toolboxes/{name}`) ;
   - `workiq_identity_mismatch` → l'utilisateur s'est connecté au navigateur avec un autre compte M365 que celui de Teams.
3. **Tester le jeton et la politique hors Teams** : exécuter la sonde `/me` (`whoami`), puis `ask`, puis `calendar_probe` / `mail_probe` pour distinguer un problème d'OAuth Teams d'un blocage tenant (`Allow write actions` ou plafond Copilot Credits).
4. **Ne jamais rejouer une écriture incertaine** (`WorkIQUncertain`, timeout ou réponse sans `id`) : demander à l'utilisateur de vérifier son calendrier Outlook ou *Éléments envoyés* avant toute nouvelle action `[PROUVÉ]` (POC `workiq_scheduling.py`).
