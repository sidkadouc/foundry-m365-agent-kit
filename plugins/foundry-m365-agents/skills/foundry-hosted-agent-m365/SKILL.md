---
name: foundry-hosted-agent-m365
description: Construire, tester en local, déployer et exposer un hosted agent Microsoft Foundry en protocole Activity natif avec route invocations dans Microsoft Teams et Microsoft 365 Copilot — couvre azd deploy, cold start, refresh sessions, GODEBUG, erreurs 403, streaming, notifications proactives et pièges terrain.
---

# Hosted agent Microsoft Foundry pour Teams et Microsoft 365 Copilot

Cette skill capitalise les décisions d'architecture, modes opératoires et pièges terrain pour un **hosted agent Microsoft Foundry** exposant simultanément le **protocole Activity natif** (`activity` 2.0.0) et une **route `/invocations`** (`invocations` 1.0.0) vers Microsoft Teams et Microsoft 365 Copilot.

> **Frontière avec `microsoft-foundry`** : pour le générique Foundry (création de projet, déploiement de modèles, quotas, RBAC générique, réseau privé générique, observabilité et évaluations standards), déléguer à la skill **`microsoft-foundry`**. Cette skill traite exclusivement la couche **Activity natif + `/invocations` + exécution locale + publication et exploitation Teams / M365 Copilot**.

## Légende des niveaux de certitude

- **`[PROUVÉ]`** : vérifié par exécution réelle sur un projet Foundry hébergé déployé dans Teams et Microsoft 365 Copilot.
- **`[DOCUMENTÉ]`** : documenté sur Microsoft Learn (URL + mois de vérification `vérifié 2026-12`).
- **`[DÉDUIT]`** : conséquence logique d'éléments prouvés ou documentés, à revalider selon le contexte cible.

## Quand activer cette skill (et quand déléguer)

- **Activer `foundry-hosted-agent-m365`** pour :
  - câbler `ActivityAgentServerHost` (`POST /activity/messages`) et une route `POST /invocations` dans un même conteneur ;
  - exécuter et tester un hosted agent Activity en local (`expectReplies`, Playground, `azd ai agent run`) ;
  - publier dans Microsoft Teams et Microsoft 365 Copilot (`Shared`/`Tenant`, paquet personnel, VNet `enable_m365_public_endpoint`) ;
  - diagnostiquer les incidents terrain : `EOF` HTTP/2 `azd` (`GODEBUG=http2client=0`), HTTP `403` sur `/invocations` REST, sessions épinglées après `azd deploy`, cold start, doublons de streaming ou d'accueil, proactif 1:1 et conflits `FoundryStorage` `409`.
- **Déléguer à `microsoft-foundry`** pour :
  - scafolder un agent générique, provisionner un projet Foundry, choisir ou déployer un modèle, vérifier les quotas/régions, configurer le RBAC ou le réseau privé Foundry générique, et lancer des évaluations ou traces génériques.

## Arbre de décision : Activity natif vs Responses traduit

| Besoin | Responses + traduction de canal | Activity natif (`azure-ai-agentserver-activity`) |
| --- | --- | --- |
| Réponses texte simples | Suffisant `[DOCUMENTÉ]` | Possible `[DOCUMENTÉ]` |
| Streaming progressif dans Teams 1:1 | Non pris en charge `[DOCUMENTÉ]` | Pris en charge (`context.streaming_response`) `[PROUVÉ]` |
| Cartes adaptatives interactives (`Action.Submit` / `Action.Execute`) | Non pris en charge `[DOCUMENTÉ]` | Pris en charge (handlers dédiés) `[PROUVÉ]` |
| Accueil à l'installation et notifications proactives 1:1 | Non pris en charge `[DOCUMENTÉ]` | Pris en charge (`installationUpdate` + `ConversationReference`) `[PROUVÉ]` |
| Lecture de l'identité Entra vérifiée (`aadObjectId`, `tenantId`) | Limité `[DÉDUIT]` | Direct sur l'enveloppe Activity + `RequestContext` `[PROUVÉ]` |

Publier un agent Responses vers Teams **ne le convertit pas** en Activity natif : il faut embarquer l'adaptateur Activity et déclarer `activity` dans la configuration conteneur `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/native-activity-adapter, vérifié 2026-12).

## Déclaration minimale double protocole (`azure.yaml`)

Déclarer `activity` et `invocations` **aux deux endroits** (conteneur et endpoint) sans jamais injecter de variable réservée `FOUNDRY_*`, `AGENT_*` ou `APPLICATIONINSIGHTS_CONNECTION_STRING` `[PROUVÉ]` :

```yaml
services:
  mon-agent:
    host: azure.ai.agent
    config:
      container:
        protocols:
          - protocol: activity
            version: "2.0.0"
          - protocol: invocations
            version: "1.0.0"
      agentEndpoint:
        protocols:
          - activity
          - invocations
```

## Triage rapide des incidents terrain

| Symptôme | Cause probable | Remède immédiat |
| --- | --- | --- |
| `400 invalid_payload` au `azd deploy` | Variable réservée (`APPLICATIONINSIGHTS_CONNECTION_STRING`, `FOUNDRY_*`, `AGENT_*`) dans `azure.yaml` `[PROUVÉ]` | Retirer la variable de `azure.yaml` (injectée par Foundry) |
| `create_agent: ... EOF` sur `azd` | Client HTTP/2 Go incompatible avec le plan de données Foundry `[PROUVÉ]` | Définir `GODEBUG=http2client=0` |
| HTTP `403` sur `/invocations` en REST brut | Session / jeton non géré comme par `azd` `[PROUVÉ]` | Utiliser `azd ai agent invoke <agent> --protocol invocations '<json>'` |
| L'ancien code répond dans Teams après `azd deploy` | Session Teams encore épinglée sur l'ancienne version `[PROUVÉ]` | Supprimer les sessions obsolètes (`DELETE .../endpoint/sessions/{id}`) |
| Réponse Teams affichée en double | Dernier chunk Agent Framework répète le texte complet `[PROUVÉ]` | Dédupliquer le flux avant `queue_text_chunk` |
| Copilot répond « impossible de vous identifier » | `msteams:COPILOT` arrive en `conversationType=groupChat` `[PROUVÉ]` | Accepter `channelId == "msteams:COPILOT"` en plus de Teams `personal` |
| `409 FoundryStorageConflictError` à l'installation | `installationUpdate` + `conversationUpdate` concurrents `[PROUVÉ]` | Retry backoff sur 409 + clé `set_if_absent` avec TTL |

## Cycle de livraison recommandé

1. **Structurer l'hôte multi-protocole** (`ActivityAgentServerHost` + Starlette `Route("/invocations")`) et le contrôle d'identité Entra strict — voir [`references/activity-protocol-and-invocations.md`](references/activity-protocol-and-invocations.md).
2. **Valider en local avant tout déploiement Azure** (tests unitaires, modèle scripté, port `8088`, `deliveryMode: "expectReplies"`, Microsoft 365 Agents Playground ou `azd ai agent run`) — voir [`references/local-dev-and-testing.md`](references/local-dev-and-testing.md).
3. **Déployer, vérifier les sondes `/invocations` et rafraîchir les sessions Teams** (éviter les pièges variables réservées, `GODEBUG=http2client=0`, 403 REST brut, épinglage de version, cold start) — voir [`references/deployment-sessions-and-pitfalls.md`](references/deployment-sessions-and-pitfalls.md).
4. **Publier vers Teams et Microsoft 365 Copilot** (`Shared`/`BotServiceRbac` vs `Tenant`/`BotServiceTenant`, paquet personnel, écarts du canal `msteams:COPILOT`, mode VNet avec `enable_m365_public_endpoint`) — voir [`references/teams-and-copilot-publishing.md`](references/teams-and-copilot-publishing.md).
5. **Concevoir l'état partagé et le proactif 1:1** (`FoundryStorage` inter-sessions, gestion des conflits HTTP 409, récupération `ConversationNotFound`, poussée quasi-instantanée + routine de filet de sécurité) — voir [`references/proactive-and-shared-state.md`](references/proactive-and-shared-state.md).

## Règles d'or terrain (à ne jamais contourner)

- **Variables injectées par la plateforme** `[PROUVÉ]` : ne jamais déclarer `FOUNDRY_*`, `AGENT_*` ni `APPLICATIONINSIGHTS_CONNECTION_STRING` dans `azure.yaml` (`400 invalid_payload` au déploiement).
- **Authentification utilisateur dans Teams** `[PROUVÉ]` : pas de SSO ni de passthrough `UserEntraToken` derrière Azure Bot Service ; extraire `(tenantId, aadObjectId)` de l'Activity vérifiée et vérifier `get_request_context()`.
- **Identité d'agent vs blueprint** `[PROUVÉ]` : attribuer les rôles Azure (`Foundry User`, anciennement *Azure AI User*) à l'**identité d'instance** de l'agent, jamais au principal *blueprint* (`PrincipalTypeNotSupported`).
- **Canal Copilot (`msteams:COPILOT`)** `[PROUVÉ]` : un fil Copilot 1:1 arrive avec `conversationType == "groupChat"` ; ne pas le rejeter sur un filtre `personal`, ne jamais y mémoriser de référence proactive et ne pas y envoyer d'écran d'accueil sur `installationUpdate`.
- **Déduplication du streaming Agent Framework** `[PROUVÉ]` : `agent.run(stream=True)` réémet le texte complet en fin de tour ; dédupliquer avant `queue_text_chunk`, sinon chaque réponse Teams est affichée en double.
- **Après chaque `azd deploy`** `[PROUVÉ]` : supprimer les sessions hébergées épinglées sur d'anciennes versions (`DELETE .../endpoint/sessions/{id}`) ; sinon les utilisateurs Teams restent bloqués sur l'ancien conteneur même si leur session est `idle`.
- **Fiabiliser `azd` et `/invocations`** `[PROUVÉ]` : utiliser `$env:GODEBUG='http2client=0'` contre les erreurs `EOF` HTTP/2 Go, et préférer `azd ai agent invoke <agent> --protocol invocations '<json>'` lorsque l'appel REST brut renvoie HTTP `403`.

## Index des références

| Fichier | Quand le lire |
| --- | --- |
| [`references/activity-protocol-and-invocations.md`](references/activity-protocol-and-invocations.md) | Câbler `ActivityAgentServerHost`, `POST /activity/messages`, `POST /invocations`, Pydantic `Activity`, cartes, identité, streaming |
| [`references/local-dev-and-testing.md`](references/local-dev-and-testing.md) | Lancer et tester sans Azure : pyramide locale, `expectReplies`, Playground, `azd ai agent run`, bouchons embarqués |
| [`references/teams-and-copilot-publishing.md`](references/teams-and-copilot-publishing.md) | Publier en `Shared`/`Tenant`, paquet personnel vs catalogue org, écarts Teams vs Copilot, VNet `enable_m365_public_endpoint` |
| [`references/deployment-sessions-and-pitfalls.md`](references/deployment-sessions-and-pitfalls.md) | Déployer (`azd`), contourner `EOF`/`GODEBUG` et `403`, gérer cold start, refresh de sessions, routines et logs App Insights |
| [`references/proactive-and-shared-state.md`](references/proactive-and-shared-state.md) | Partager l'état entre conteneurs (`FoundryStorage`), gérer les 409, envoyer du proactif 1:1 Teams et survivre à `ConversationNotFound` |

## Ce qui reste à qualifier

- **Snapshots mémoire Foundry** (`enable_memory_snapshot: true`) : documenté en preview pour réduire le cold start `[DOCUMENTÉ]` (vérifié 2026-12), non encore mesuré en production avec `ActivityAgentServerHost`.
- **Activation effective de `BotServiceTenant` après publication Tenant** : en REST, la publication ne remplace pas un schéma `BotServiceRbac` déjà présent `[DOCUMENTÉ]` et `[PROUVÉ]` ; vérifier le `PATCH` explicite de `authorization_schemes` et le comportement réel de `ctx.original_subject` sur chaque tenant cible.
- **Publication Teams bout en bout depuis un projet Foundry 100 % privé** (`enable_m365_public_endpoint: true`) : téléchargement du paquet et configuration vérifiés, réception réelle d'un message Teams sur l'exception publique filtrée IP restant à valider sur environnement client.
- **Limites de timeout canal Copilot (~15 s)** : vérifier le comportement des mises à jour informatives sur les tours multi-outils longs selon l'évolution du client Microsoft 365 Copilot.

## Sources

- Microsoft Learn — *Native Activity protocol for Microsoft Foundry hosted agents* : https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/native-activity-adapter (vérifié 2026-12)
- Microsoft Learn — *Azure AI Agent Server Activity client library for Python* : https://learn.microsoft.com/en-us/python/api/overview/azure/ai-agentserver-activity-readme?view=azure-python (vérifié 2026-12)
- Microsoft Learn — *Publish agents to Microsoft Copilot and Microsoft Teams* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot (vérifié 2026-12)
- Microsoft Learn — *Publish agents to Microsoft 365 and Teams by using the REST API* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot-virtual-network (vérifié 2026-12)
- Microsoft Learn — *Run a hosted agent locally with the Azure Developer CLI* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/run-hosted-agent-locally (vérifié 2026-12)
- Microsoft Learn — *Manage hosted agents* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/manage-hosted-agent (vérifié 2026-12)
- Microsoft Learn — *Enable memory snapshots for hosted agents* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/use-hosted-agent-memory-snapshots (vérifié 2026-12)
- Microsoft Learn — *Create and Deploy a Custom Engine Agent with Microsoft 365 Agents SDK* : https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/create-deploy-agents-sdk (vérifié 2026-12)
