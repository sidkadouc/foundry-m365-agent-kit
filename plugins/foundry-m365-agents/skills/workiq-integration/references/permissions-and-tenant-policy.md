# Permissions Work IQ et politique de gouvernance du tenant

Toute intégration Work IQ combine **quatre couches d'autorisation** : authentification Microsoft Entra (utilisateur + app), scopes OAuth délégués, droits Microsoft 365 natifs de l'utilisateur signé, et couche de politique Rego évaluée à chaque requête `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/work-iq/mcp/policy-governance-mcp, vérifié 2026-12). Une politique favorable ne peut **jamais** accorder plus de droits que ceux de l'utilisateur.

## Inventaire complet des scopes exposés par le principal de service Work IQ

Le principal de service Work IQ (URI d'application `api://workiq.svc.cloud.microsoft`) expose **six** permissions déléguées dans `oauth2PermissionScopes` et **zéro** rôle applicatif (`appRoles` vide). Toutes exigent le consentement administrateur `[PROUVÉ]` (labo Work IQ).

| Scope | Documenté sur Learn ? | Rôle réel observé sur tenant | Recommandation |
| --- | --- | --- | --- |
| `WorkIQAgent.Ask` | Oui `[DOCUMENTÉ]` | Accès complet : 12 outils MCP (dont écritures si politique ouverte), `ask`, `list_agents`, `retrieve`, `fetch`, REST, A2A `[PROUVÉ]` | **Choix par défaut** (seul scope nécessaire) |
| `WorkIQ.Read` | Oui `[DOCUMENTÉ]` | Modèle alternatif lecture seule : 7 outils MCP (ni `ask`, ni écriture), refuse REST (403) et A2A (-32004). **Instable** sur le tenant de test `[PROUVÉ]` | Alternative lecture seule garantie par app, une fois stabilisé |
| `WorkIQ.Act` | Oui `[DOCUMENTÉ]` | Équivalent en pratique à `Ask` (12 outils, REST, A2A), sauf `list_agents` bloqué et évaluateur de politique instable `[PROUVÉ]` | **Ne pas accorder** (inutile en plus d'`Ask`) |
| `WorkIQAgent.Ask.Selected` | **Non** | **Ancienne permission obsolète** (confirmé en interne Microsoft en déc. 2026). Renvoie HTTP 403 corps vide partout `[PROUVÉ]` | **Ne jamais utiliser** |
| `WorkIQSettings.Read.All` | Non | Lecture admin des politiques Work IQ (`/api/policies/*`). HTTP 403 sur MCP/REST/A2A `[PROUVÉ]` | Admin uniquement |
| `WorkIQSettings.ReadWrite.All` | Non | Lecture/écriture admin des politiques Work IQ (`/api/policies/*`) `[PROUVÉ]` | Admin uniquement |

> **Point de vérification OAuth** : la métadonnée publique `https://workiq.svc.cloud.microsoft/.well-known/oauth-protected-resource/mcp` n'annonce qu'un seul `scopes_supported` : `WorkIQAgent.Ask` `[PROUVÉ]` (labo Work IQ).

## Matrice prouvée : scope × protocole / outil

Tests réalisés avec un jeton OBO portant **exactement** le claim `scp` indiqué (vérifié à chaque appel) `[PROUVÉ]` (labo Work IQ `results.jsonl`) :

| Claim `scp` du jeton | MCP `tools/list` | `list_agents` | `fetch /me` | `retrieve` | `ask` (MCP) | `create_entity /me/events` | REST chat | A2A `SendMessage` |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `WorkIQAgent.Ask` | 12 outils (lecture + écriture) | ✅ 200 | ✅ 200 | ✅ 200 | ✅ 200 | 🔒 403 politique tenant | ✅ 200 | ✅ 200 |
| `WorkIQ.Read` | 7 outils (lecture seule) | ❌ 403 provider non activé | ⚠️ instable (`InternalError` sur mail/events) | ✅ 200 | ❌ JSON-RPC `-32600` | ❌ outil absent (`-32600`) | ❌ HTTP 403 | ❌ JSON-RPC `-32004` |
| `WorkIQ.Act` | 12 outils | ❌ 403 provider non activé | ✅ 200 | ✅ 200 | ✅ 200 | ❌ `InternalError` politique | ✅ 200 | ✅ 200 |
| `WorkIQ.Read` + `WorkIQ.Act` | 12 outils | ❌ 403 provider non activé | ⚠️ `InternalError` | ✅ 200 | ✅ 200 | ❌ `InternalError` politique | ✅ 200 | ✅ 200 |
| `WorkIQAgent.Ask.Selected` | ❌ HTTP 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 (même `/a2a/{agentId}/`) |
| `WorkIQSettings.Read.All` | ❌ HTTP 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 | ❌ 403 |

### Conséquences architecturales

1. **`WorkIQ.Read` n'est PAS un complément de `WorkIQAgent.Ask`** : `Ask` inclut déjà toute la lecture. Retirer `WorkIQ.Read` et `WorkIQ.Act` de toute app qui a déjà `WorkIQAgent.Ask` (principe du moindre privilège) `[PROUVÉ]` (labo Work IQ, POC `setup_workiq.py`).
2. **Scope OAuth explicite vs `/.default`** : dans une connexion OAuth Foundry, demander `api://workiq.svc.cloud.microsoft/WorkIQAgent.Ask` plutôt que `/.default` évite d'hériter d'autres scopes ajoutés par erreur sur l'app Entra `[PROUVÉ]` (POC `setup_workiq.py`).
3. **Avec `WorkIQ.Read`, pas d'agentic retrieval côté Microsoft** : l'outil `ask`, REST et A2A sont refusés. L'agent Foundry doit implémenter sa propre boucle RAG sur `retrieve` — et vérifier la stabilité du chemin `Read` sur le tenant avant mise en production `[PROUVÉ]` (labo Work IQ).

## Politique tenant « Allow write actions » (M365 Admin Center)

Chemin console : **Microsoft 365 admin center → Agents → Tools → Work IQ MCP → Policy** `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/work-iq/mcp/policy-governance-mcp, vérifié 2026-12) `[PROUVÉ]` (labo Work IQ).

### Réglages constatés dans la console (portée : tout le tenant)

Chaque section précise explicitement *« for MCP tools »* ; il n'existe aucun filtre par application, agent ou utilisateur dans cette vue `[PROUVÉ]` (labo Work IQ) `[DOCUMENTÉ]` (vérifié 2026-12) :

| Section | Contrôles observés | État par défaut |
| --- | --- | --- |
| **Path Access** | Interrupteurs par famille de données : User's own data, Directory, SharePoint, Planner, OneDrive, Groups, Teams, Chats, Shared, Rooms, Search, Business Applications, Copilot Connectors, Frontier tuning, User memory… | Enabled |
| **Query Limits** | Deep paging, Continuation-token paging | Enabled |
| **Collection Limits** | Default page size (`25`), Chat-message page size (`20`, défaut annoncé `10`) | Borné |
| **Mutations** | Réglage maître **Allow write actions**, plus sous-options *Allow create*, *Allow partial update*, *Allow replace*, *Allow delete* | **Disabled** (lecture seule) |

- **Délai de propagation** : jusqu'à **24 heures** après modification `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/work-iq/mcp/policy-governance-mcp, vérifié 2026-12).
- **Erreur renvoyée en MCP quand Mutations = Disabled** : HTTP 200 JSON-RPC avec `isError: true`, `statusCode: 403`, `error: "Access denied by WorkIQ policy."` (ou `"Path is not in the policy allowlist"` selon version/règle) `[PROUVÉ]` (labo Work IQ `results.jsonl`, POC).
- **Règle de développement** : traiter tout refus de politique comme une **décision de gouvernance**, jamais comme une panne transitoire à réessayer `[DOCUMENTÉ]` (vérifié 2026-12).

## Comment garantir le blocage de l'écriture sur les 3 protocoles

Aujourd'hui, **aucun réglage console** ne permet de dire « cette app peut utiliser `ask` mais aucune action d'écriture ». Appliquer une défense en couches `[PROUVÉ]` (labo Work IQ) :

1. **Niveau tenant (MCP)** : conserver **Allow write actions = Disabled** dans le M365 Admin Center `[PROUVÉ]`.
2. **Niveau toolbox Foundry (MCP)** : restreindre `allowed_tools` à `["fetch", "ask"]` (ou `["fetch", "ask", "retrieve"]`). Toute tentative d'appel à `create_entity` est bloquée en amont avec JSON-RPC `-32003 "not permitted by allowed_tools"` `[PROUVÉ]` (POC `setup_workiq.py`, session d'intégration).
3. **Niveau code client (A2A)** : rejeter ou annuler systématiquement toute réponse `TASK_STATE_INPUT_REQUIRED` de type `confirmation_required`. Sans reprise explicite, rien n'est écrit `[PROUVÉ]` (labo Work IQ).
4. **Niveau protocole (Q&A pur)** : utiliser MCP `ask` (lecture seule par construction) ou REST (aucune action supportée par le produit) `[PROUVÉ]` `[DOCUMENTÉ]`.
5. **Niveau app Entra (barrière absolue multi-protocoles)** : si le client exige une lecture seule garantie par token, passer au scope `WorkIQ.Read` seul (en acceptant la perte de `ask`/REST/A2A et après validation de sa stabilité sur le tenant) `[PROUVÉ]` (labo Work IQ).

## Contrats de politiques par agent (preview / Agent 365)

Annoncé à Ignite 2026 et observé dans le code du M365 Agents Toolkit (`workIqPolicyClient.ts`), un modèle granulaire par agent existe en API non documentée sur Learn `[PROUVÉ]` (labo Work IQ `policy_contracts.json`) :

- **Endpoints** : `GET /api/policies/contracts` et `PUT/GET/DELETE https://workiq.svc.cloud.microsoft/api/policies/agents/{titleId}` (scope `WorkIQSettings.ReadWrite.All`, admin uniquement).
- **Format** : `{schemaVersion: 1, appId, capabilities: [{name, contractVersion: "v1", configuration: {…}}]}` (origine `declarative-agent`, `DA Manifest v1.9`).
- **13 contrats exposés** : `Dataverse`, `Email`, `EmailActions`, `Meetings`, `MeetingActions`, `OneDriveAndSharePoint`, `OneDriveAndSharePointActions`, `People`, `TeamsMessages` (éditables) ; `EmbeddedKnowledge`, `GraphConnectors`, `ScenarioModels`, `WebSearch` (lecture seule).
- **Effets par activité** : `allow`, `deny`, `approve`. Exemples de valeurs par défaut observées :
  - `EmailActions` : `send: deny`, `manage_auto_reply/folders/rules: deny`, `triage: allow`, `delete: allow`.
  - `MeetingActions` : `schedule: allow`, `update: allow`, `cancel: deny` `[PROUVÉ]` (labo Work IQ).
- **Limite constatée** : un `PUT` accepté (HTTP 201/200) sur un `titleId` fictif lié à une app générique n'a eu **aucun effet** sur les appels réels, même après 10 minutes, et `DELETE` a échoué (`"A non-empty request body is required"`). Ce mécanisme cible les agents enregistrés et approuvés dans **Agent 365** appelant avec leur **identité d'agent Entra propre** — **à qualifier en preview** `[PROUVÉ]` (labo Work IQ).
