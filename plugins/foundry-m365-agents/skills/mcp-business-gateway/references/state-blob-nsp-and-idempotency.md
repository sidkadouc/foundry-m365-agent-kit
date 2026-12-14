# Stockage d'état sur Azure Blob, NSP, conflits ETag et idempotence

Une passerelle MCP métier (en pilote avec simulateur persistant, ou en production pour stocker les clés d'idempotence, verrouillages et états transitoires) doit persister son état de façon **sans clé partagée**, **protégée réseau** et **résistante à la concurrence** (`[PROUVÉ]`).

## 1. Architecture de persistance : Azure Blob + Managed Identity + NSP / PE

### Accès sans secret (`[PROUVÉ]`)
- `allowSharedKeyAccess: false` sur le compte de stockage : aucune clé de compte ni SAS statique.
- La Container App ACA s'authentifie via son **identité managée** contre `https://storage.azure.com/.default` (appels REST Blob directs ou SDK Azure Storage).
- Attribution RBAC **au grain conteneur** uniquement : `Storage Blob Data Contributor` sur le conteneur dédié (ex. `itsm-state`), jamais au niveau du groupe de ressources ou du compte complet si d'autres conteneurs coexistent (`[PROUVÉ]`).
- Prévoir une interface abstraite de stockage (`CaseBackend` / `StateBackend`) avec :
  - `MemoryCaseBackend` pour les tests unitaires rapides ;
  - `BlobCaseBackend` comme implémentation légère et économique par défaut ;
  - `CosmosCaseBackend` optionnel si la volumétrie ou le requêtage multi-index l'impose (`[PROUVÉ]` / `[DÉDUIT]`).

### Isolation réseau du stockage (`[PROUVÉ]` / `[DOCUMENTÉ]`)
- **Mode hors VNet sous Azure Policy stricte** : `publicNetworkAccess: 'SecuredByPerimeter'` + association à un **Network Security Perimeter (NSP)** en mode `Enforced` avec règle entrante autorisant la souscription (`subscriptions: [{ id: subscription().id }]`) (`[PROUVÉ]` / `[DOCUMENTÉ]` [NSP for Azure Storage](https://learn.microsoft.com/en-us/azure/storage/common/storage-network-security-perimeter), oct. 2026).
- **Mode entreprise VNet** : `publicNetworkAccess: 'Disabled'` + **Private Endpoint `blob`** dans `snet-pe` + zone DNS privée `privatelink.` + `blob.core.windows.net` (`[PROUVÉ]`).

## 2. Concurrence optimiste par ETag (`If-Match` / `If-None-Match`)

Sur Azure Blob Storage, la concurrence optimiste évite d'écraser silencieusement une écriture concurrente (`[PROUVÉ]` / `[DOCUMENTÉ]`) :

| Opération | En-tête HTTP envoyé au Blob | Comportement en cas de course |
| --- | --- | --- |
| **Lecture** | `GET /<conteneur>/<cle>` | Retourne le contenu JSON + l'en-tête `ETag` courant |
| **Création atomique (ne doit pas exister)** | `PUT` avec `If-None-Match: *` | HTTP `409 Conflict` ou `412 Precondition Failed` si un autre appel vient de créer le blob (`CaseConflict`) |
| **Mise à jour conditionnelle** | `PUT` avec `If-Match: <etag>` | HTTP `412 Precondition Failed` si l'état a changé entre lecture et écriture (`CaseConflict`) |

Côté modèle métier, doubler la concurrence stockage par un champ **`expectedVersion`** sur les mutations de dossiers/tickets/tâches : si le client (ou une carte Teams ancienne) envoie une version périmée, la passerelle renvoie `409 Conflict` avec l'état courant à relire (`[PROUVÉ]`).

## 3. Retour d'expérience réel : le bug de conflit stockage HTTP 409

### Ce qui s'est produit en production pilote (`[PROUVÉ]`)

Lors de l'ouverture d'une conversation Teams ou d'un premier message, Microsoft Teams peut délivrer **plusieurs événements en parallèle** dans la même seconde (`installationUpdate`, `membersAdded`, puis premier `message` utilisateur). Les handlers exécutaient des `PUT` concurrents sur le même état de session/stockage, déclenchant :
- `FoundryStorageConflictError` (HTTP `409 Conflict`) ;
- un message d'erreur visible côté utilisateur (*« Impossible de vérifier le dossier »*) ;
- l'envoi de **cartes de bienvenue en double ou en triple** (`[PROUVÉ]`).

### Les 4 remèdes combinés et validés (`[PROUVÉ]`)

1. **Sérialisation par conversation côté agent** : maintenir un verrou `asyncio.Lock` indexé par clé de conversation (`tenant + conversationId`) afin que deux événements arrivant simultanément pour la même conversation s'exécutent en séquence et non en concurrence.
2. **Retry borné avec relecture sur 409/412** : en cas de `CaseConflict` / `409`, relire la dernière version de l'état, ré-appliquer la transition métier si elle est toujours valide, et réessayer (ex. jusqu'à **4 tentatives** avec backoff `0,15 s × (tentative + 1)`).
3. **Déduplication persistante des événements d'installation** : avant d'envoyer une carte de bienvenue, appeler `set_if_absent` (`If-None-Match: *`) sur une clé fenêtrée dans le temps (ex. `install-screen:<oid>:<epoch // 120>`), complétée par un repli en mémoire. Sur le canal Copilot (`msteams:COPILOT`), ignorer l'événement `installationUpdate` pour éviter les doublons de bienvenue.
4. **Ne jamais avaler silencieusement un 409 sur une écriture métier** : après épuisement des retries, renvoyer une erreur explicite invitant l'utilisateur à rafraîchir plutôt que d'afficher un faux succès.

## 4. Clés d'idempotence sur toutes les créations

Toute opération qui crée une ressource métier (création de ticket, déclaration d'arrivée, enregistrement de demande) doit supporter un en-tête **`Idempotency-Key`** (`[PROUVÉ]`) :

### Mécanisme atomique validé (`[PROUVÉ]`)

1. **Dérivation de la clé de stockage** : `once/<hash-de-la-cle-et-operateur>.json` (ou partitionné par `oid` utilisateur + opération pour empêcher toute collision inter-utilisateurs).
2. **Verrouillage avant/après écriture** :
   - Si une entrée existe déjà pour `Idempotency-Key` :
     - **Même empreinte de payload** → retourner immédiatement la réponse/référence existante (rejeu sûr sans doublon).
     - **Empreinte de payload différente** → rejeter avec `409 idempotency_conflict` (empêche la réutilisation accidentelle d'une clé pour deux demandes différentes).
   - Sinon, persister l'entrée de façon atomique via `set_if_absent` (`PUT` + `If-None-Match: *`).
3. **Côté client agent** : calculer une clé d'idempotence déterministe à partir de l'identifiant d'approbation/carte (ou de l'identifiant d'activité Teams), afin qu'un double-clic sur un bouton **Confirmer** produise la **même** `Idempotency-Key` et ne crée jamais deux dossiers (`[PROUVÉ]`).
4. **Côté carte de confirmation** : invalider le jeton d'approbation dès la première confirmation traitée et afficher la référence déjà créée si l'utilisateur clique une seconde fois (`[PROUVÉ]`).
