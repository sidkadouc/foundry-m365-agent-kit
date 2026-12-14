# Historique court, notifications dans le fil et repli `ORCHESTRATION_MODE=legacy`

## 1. Un tour = une session neuve (`agent.create_session()`)

Plutôt que de conserver en mémoire une session Agent Framework vivante d'un message Teams au suivant, le patron éprouvé crée **une session neuve à chaque tour** (`session = agent.create_session()`) `[PROUVÉ: ADR-007, harness.py]` :

- **Aucune approbation bloquée en mémoire** : comme les `user_input_requests` sont transformés en Adaptive Cards exécutées hors modèle, une session persistante resterait coincée dans l'attente d'une réponse d'approbation qui ne reviendra jamais `[PROUVÉ: ADR-007]`.
- **Tolérance totale aux redémarrages et au passage à zéro** : dans un conteneur hébergé Foundry, deux tours consécutifs d'un même utilisateur peuvent atterrir sur deux instances différentes ou après un recyclage `[PROUVÉ: retour terrain POC, harness.py]`.
- **Zéro fuite entre utilisateurs** : l'état du tour vit dans une `Toolbox` jetable et la session disparaît dès la fin de `turn()`.

## 2. Rejeu d'un historique court persisté

Pour offrir une conversation fluide (« et son matériel ? », « prépare son dossier », « envoie les identifiants ») sans dérive de contexte ni coût excessif, rejouer un historique court stocké dans le `ConversationStore` de l'hôte (`FoundryStorage` en hébergement, `MemoryConversationStore` en tests) `[PROUVÉ: harness.py, storage.py]` :

| Paramètre | Valeur éprouvée | Effet |
| --- | --- | --- |
| Clé de stockage | `agentic-history:{oid}` | Isolation stricte par utilisateur authentifié `[PROUVÉ: harness.py]`. |
| Fenêtre en messages | `HISTORY_TURNS = 8` (16 messages max) | Suffisant pour suivre un dossier sur une journée de travail sans saturer le contexte `[PROUVÉ: harness.py]`. |
| Durée de vie (`HISTORY_TTL`) | `12 * 3600` s (12 heures) | Couvre une journée complète tout en évitant les rappels obsolètes le lendemain `[PROUVÉ: harness.py]`. |
| Troncature par message | `2000` caractères (utilisateur), `4000` (assistant) | Empêche un long collage de gonfler l'état stocké et les tours suivants `[PROUVÉ: harness.py]`. |
| Format de rejeu | Liste de `Message(role, contents=[text])` passée à `agent.run(...)` | Reconstitue le fil exact avant d'ajouter le message utilisateur courant `[PROUVÉ: harness.py]`. |

### Points de vigilance sur la gestion d'historique

- **Ne jamais effacer tout l'historique sur une question de statut** : une erreur rencontrée dans le POC était d'appeler un effacement complet (`forget()`) sur certains flux ; privilégier un marquage ciblé ou l'ajout propre dans la fenêtre glissante `[PROUVÉ: retour terrain POC]`.
- **Protéger le stockage contre les écritures concurrentes (HTTP 409)** : sérialiser les tours par bureau avec un `asyncio.Lock` et implémenter des tentatives avec temporisation (`4` essais, délai `0.15 s * (attempt + 1)`) sur `FoundryStorageConflictError` / statut `409` `[PROUVÉ: storage.py]`.
- **Purger l'historique lors du reset de démo** : la tâche de réinitialisation doit effacer `agentic-history:{oid}` pour chaque profil de test afin qu'aucune référence de dossier supprimé ne pollue la démo suivante `[PROUVÉ: server.py, commit 731439e]`.

## 3. Injecter les notifications proactives dans le fil de l'agent

### Le problème d'amnésie post-notification

Dans un assistant multi-rôles, de nombreux événements arrivent de façon **proactive** (hors tour utilisateur) : arrivée déclarée par un autre rôle, création automatique d'un compte, alerte de retard ou de rupture de stock, réponse à un créneau, synthèse du matin `[PROUVÉ: technician.py, hr_desk.py]`.

Si la notification est envoyée dans Teams sans être écrite dans l'historique de l'agent, l'utilisateur qui répond immédiatement « prépare son dossier » ou « préviens le manager » provoque une **amnésie totale** : le modèle ne sait pas de quelle personne on parle, redemande le nom ou tombe sur un ancien dossier `[PROUVÉ: commit 731439e, retour terrain POC]`.

### Le correctif : `DeskAgent.note(oid, text)`

À chaque envoi proactif (`alert`, `notify_event`, `digest`, alerte de `_risk_sweep`), enregistrer une entrée synthétique dans `agentic-history:{oid}` `[PROUVÉ: harness.py, technician.py, hr_desk.py]` :

```python
async def note(self, oid: str, text: str) -> None:
    """Enregistre une notification proactive dans le fil pour éviter l'amnésie au tour suivant."""
    if not oid or not text:
        return
    await self._append(oid, ("assistant", "[Notification envoyée] " + text[:1000]))
```

- **Résultat** : dès la réponse suivante de l'utilisateur, le modèle résout le pronom (« son dossier », « relance-les ») sur le dossier fraîchement notifié, sans phrase suggérée à recopier `[PROUVÉ: technician.py, commit 731439e]`.
- **Tolérance aux pannes** : l'écriture de la note est entourée d'un `try/except` journalisé (`agentic_note_failed`) ; un échec de contexte ne bloque jamais la livraison de l'alerte Teams `[PROUVÉ: technician.py]`.
- **Sécurité** : ne jamais passer de secret dans une notification proactive ni dans `note()`.

## 4. Repli immédiat `ORCHESTRATION_MODE=legacy`

Tant que l'orchestration agentique n'a pas accumulé suffisamment de recul opérationnel — et pendant toute présentation critique — conserver un **interrupteur de repli** piloté par variable d'environnement `[PROUVÉ: ADR-007, server.py]` :

- **`ORCHESTRATION_MODE=agentic` (défaut)** : les bureaux reçoivent une instance `DeskAgent` ; les messages libres passent par `create_harness_agent`, et les notifications sortent en texte riche (plus carte d'action prête uniquement si une approbation est pertinente) `[PROUVÉ: server.py, technician.py, hr_desk.py]`.
- **`ORCHESTRATION_MODE=legacy`** : `DeskAgent` n'est pas instancié (`desk.agent = None`) ; l'assistant retombe intégralement sur le parcours déterministe par cartes et boutons, sans aucune dépendance au modèle de langage `[PROUVÉ: server.py, technician.py]`.
- **Cohabitation contrôlée en mode agentique** : `_agentic(...)` renvoie `None` sur une action de carte historique (ex. ancienne carte restée dans le fil Teams avant mise à jour) ou sur un mot-clé de réinitialisation de démo (`RESET_TO_LEGACY = True`), laissant le gestionnaire déterministe traiter proprement l'événement `[PROUVÉ: technician.py]`.
- **Drapeaux de périmètre complémentaires** : isoler les rôles ou capacités optionnelles derrière des drapeaux dédiés (ex. `NEWCOMER_DAY_ONE=0` pour couper le rôle utilisateur final jour J, ou `NEWCOMER_SPACE=1` pour réactiver un espace historique) `[PROUVÉ: server.py]`.

## Ce qui reste à qualifier

- **Compression ou résumé d'historique au-delà de 8 tours** : si un rôle mène de longues sessions d'enquête dépassant 8 échanges en continu, évaluer l'opportunité d'augmenter `HISTORY_TURNS` ou d'introduire un résumé glissant tout en contrôlant le temps de réponse `[DÉDUIT: vérifiable par mesure de latence et taux de résolution de coréférence]`.
- **Durée de conservation légale / RGPD** : ajuster `HISTORY_TTL` (12 h dans le POC) aux exigences de rétention et de purge de l'organisation cliente `[DÉDUIT: vérifiable avec le DPO / sécurité]`.

## Sources

- `ADR-007-orchestration-agentique.md`, `src/agent/agentic/harness.py`, `src/agent/storage.py`, `src/agent/technician.py`, `src/agent/hr_desk.py`, `src/agent/hosting/server.py`, commit `731439e` et retours terrain POC (`[PROUVÉ]`).
