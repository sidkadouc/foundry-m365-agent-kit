# Séparation des responsabilités : Agent 365 Calendar et Mail MCP

Ouvrir « Allow write actions » sur Work IQ MCP débloque les mutations **à l'échelle de tout le tenant** `[PROUVÉ]` (labo Work IQ). Pour permettre à un assistant métier d'envoyer une **vraie invitation Outlook** ou un **e-mail ciblé** (avec approbation humaine préalable) tout en gardant la politique Work IQ en **lecture seule**, le pattern validé consiste à séparer les responsabilités :

- **Work IQ MCP** (`https://workiq.svc.cloud.microsoft/mcp`) : **lecture seule uniquement** (`fetch`, `ask`), scope `WorkIQAgent.Ask`, politique tenant `Allow write actions = Disabled` `[PROUVÉ]` (POC `setup_workiq.py`, `docs/deploiement.md`).
- **Serveur MCP Agenda Agent 365** (`mcp_CalendarTools`) : recherche de créneaux communs et envoi d'invitations Outlook, indépendant de la politique d'écriture Work IQ `[PROUVÉ]` (POC `workiq_scheduling.py`, session d'intégration).
- **Serveur MCP Mail Agent 365** (`mcp_MailTools`) : envoi d'e-mail ou création de brouillon Outlook, indépendant de la politique d'écriture Work IQ `[PROUVÉ]` (POC `workiq_scheduling.py`, session d'intégration).

> **Alerte divergence documentation / réalité (à re-vérifier)** : la page Microsoft Learn [Mail reference (preview)](https://learn.microsoft.com/en-us/microsoft-copilot-studio/mcp-mail-tools) (vérifié 2026-12) indique que les serveurs MCP spécifiques par application (`Calendar`, `Mail`, etc.) sont en preview / « backward compatibility only » et recommande Work IQ MCP pour les nouveaux projets. Or, sur un vrai tenant en décembre 2026, ces serveurs restent le **seul moyen prouvé** d'envoyer une invitation ou un e-mail sans ouvrir les écritures Work IQ sur tout le tenant `[PROUVÉ]` `[DOCUMENTÉ]`. Prévoir un adaptateur isolé pour migrer quand les politiques Work IQ par agent (Agent 365) seront en GA.

## Endpoints, audience et permissions déléguées

Les deux serveurs sont hébergés sous la passerelle Agent 365 (audience Entra de l'application Microsoft **Agent Tools**, `<agent-tools-app-id>`), avec un chemin **spécifique au tenant** `[PROUVÉ]` (POC `setup_workiq.py`, `workiq_auth.py`) `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-agent-365/developer/tooling, vérifié 2026-12) :

| Serveur | URL MCP | Scope délégué (seul publié) |
| --- | --- | --- |
| Agenda (`mcp_CalendarTools`) | `https://agent365.svc.cloud.microsoft/agents/tenants/<tenant-id>/servers/mcp_CalendarTools` | `api://<agent-tools-app-id>/McpServers.Calendar.All` |
| Mail (`mcp_MailTools`) | `https://agent365.svc.cloud.microsoft/agents/tenants/<tenant-id>/servers/mcp_MailTools` | `api://<agent-tools-app-id>/McpServers.Mail.All` |

- Consentement administrateur requis sur l'app Entra ; ajouter `offline_access` dans la connexion OAuth2 pour le renouvellement silencieux `[PROUVÉ]` (POC `setup_workiq.py`).
- Tous les appels sont **délégués** : l'invitation est créée avec `isOrganizer: true` au nom de l'appelant et l'e-mail part depuis sa propre boîte (copie dans Éléments envoyés) `[PROUVÉ]` (session d'intégration).

## Outils exposés et noms réels observés

> **Attention aux noms d'outils** : la documentation preview Copilot Studio mentionne `mcp_MailTools_graph_mail_sendMail` / `createMessage`, alors que le serveur Agent 365 en production expose des noms PascalCase. **Toujours vérifier `tools/list` sur le serveur vivant** avant de figer `allowed_tools` `[PROUVÉ]` `[DOCUMENTÉ]` (à re-vérifier).

### Serveur Agenda (`mcp_CalendarTools`) — prouvé sur tenant réel

Limiter `allowed_tools` de la toolbox aux seuls outils utilisés `[PROUVÉ]` (POC `setup_workiq.py`, `workiq_scheduling.py`) :

| Outil | Rôle | Paramètres clés vérifiés |
| --- | --- | --- |
| `FindMeetingTimes` | Croise les disponibilités de l'organisateur et des participants (lecture seule) | `attendeeEmails`, `meetingDuration` (`"PT30M"`), `startDateTime`/`endDateTime` (locaux), `timeZone` (ex. `"Romance Standard Time"`), `maxCandidates`, `isOrganizerOptional: false`, `returnSuggestionReasons: true` |
| `CreateEvent` | Crée un vrai événement Outlook et envoie l'invitation aux participants (`attendeeEmails: []` pour un blocage personnel) | `subject`, `attendeeEmails`, `startDateTime`/`endDateTime` (UTC `"YYYY-MM-DDTHH:MM:SS"`), `timeZone: "UTC"`, `bodyContent`, `bodyContentType: "HTML"`, `location`, `isOnlineMeeting`, `allowNewTimeProposals` |
| `CancelEvent` | Annule un événement créé par l'appelant (utile pour une sonde `calendar_probe` auto-nettoyante) | `eventId`, `comment` |

Preuve de fonctionnement : `calendar_probe` a créé un événement avec 2 participants (`isOrganizer: true`, `isDraft: false`, `eventId` non vide), les boîtes ont reçu l'invitation, puis `CancelEvent` l'a annulé (`cancelled: true`) avec politique Work IQ toujours fermée `[PROUVÉ]` (session d'intégration).

### Serveur Mail (`mcp_MailTools`) — prouvé sur tenant réel

Limiter `allowed_tools` à `["SendEmailWithAttachments", "CreateDraftMessage"]` `[PROUVÉ]` (POC `setup_workiq.py`, `workiq_scheduling.py`) :

| Outil | Rôle | Paramètres clés vérifiés |
| --- | --- | --- |
| `SendEmailWithAttachments` | Envoie un e-mail au nom de l'appelant | `to` (liste d'adresses), `subject` (≤ 250 car.), `body`, `contentType: "HTML"` |
| `CreateDraftMessage` | Repli propre : dépose un brouillon dans *Brouillons* Outlook si l'envoi direct est refusé par une politique | Mêmes paramètres |

Preuve de fonctionnement : `mail_probe` a renvoyé HTTP 200 `"Email sent successfully"`, `outcome: "sent"` et un `messageId` vérifié (deux copies non-brouillon constatées : envoyée et reçue), politique Work IQ toujours en lecture seule `[PROUVÉ]` (session d'intégration).

## Pièges techniques d'implémentation

1. **Format de réponse non JSON pur** : les serveurs MCP Agent 365 renvoient du texte de la forme `"Message.\n{...json...}\nCorrelationId: ..."`. Un `json.loads()` direct échoue ; extraire le premier objet à partir du premier `{` avec `json.JSONDecoder().raw_decode()` `[PROUVÉ]` (POC `workiq_scheduling.py`, checkpoint 188).
2. **Ne jamais annoncer un envoi sans preuve** :
   - `CreateEvent` : exiger un `data["id"]` non vide. Si le serveur renvoie du texte contenant `"success"` sans `id`, ou sur `TimeoutException` / `TransportError` après envoi, lever `WorkIQUncertain` (aucun rejeu, aucun lien de secours) `[PROUVÉ]` (POC `workiq_scheduling.py`).
   - `SendEmailWithAttachments` : vérifier `data.get("data", {}).get("sent") is True` ; ne basculer sur `CreateDraftMessage` que sur refus explicite (`403` / `denied` / `policy`) sans données envoyées `[PROUVÉ]` (POC `workiq_scheduling.py`).
3. **Chaîne de repli sûre pour les écritures** :
   - *Agenda* : `CreateEvent` confirmé sur carte → sinon (refus *avant* écriture) lien de composition Outlook pré-rempli (`https://outlook.office.com/calendar/deeplink/compose?...`, jamais présenté comme envoyé).
   - *Mail* : `SendEmailWithAttachments` confirmé sur carte → si refusé, `CreateDraftMessage` (brouillon dans Outlook) → si refusé, remise manuelle `[PROUVÉ]` (POC `workiq_scheduling.py`).
4. **Données sensibles dans les e-mails** : ne jamais journaliser le texte de réponse ni d'erreur d'un appel `mail` (un serveur peut refléter le corps du message, par ex. un secret temporaire type TAP) : ne loguer que la longueur ou le nom d'outil `[PROUVÉ]` (POC `workiq_scheduling.py`).
5. **Provisioning des toolboxes Foundry** : créer deux connexions par serveur (`OAuth2` pour Teams + `UserEntraToken` hors Teams), préfixer le nom d'outil par `{server_label}___` (`calendar___CreateEvent`, `mail___SendEmailWithAttachments`), et **promouvoir** chaque nouvelle version via `PATCH .../toolboxes/{name}?api-version=v1` (`{"default_version": version}`) `[PROUVÉ]` (POC `setup_workiq.py`).
6. **Consentements utilisateur multiples** : chaque connexion OAuth Foundry possède son propre cycle de consentement ; un utilisateur Teams peut donc voir la carte **Autoriser** une fois pour Work IQ, une fois pour Agenda, et une fois pour Mail au premier envoi `[PROUVÉ]` (checkpoint 188, session d'intégration). En mode direct PKCE, un seul refresh token par utilisateur peut obtenir des jetons d'accès pour les trois scopes successivement `[PROUVÉ]` (POC `workiq_auth.py`).
