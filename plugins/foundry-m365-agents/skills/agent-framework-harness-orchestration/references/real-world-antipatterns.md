# Catalogue des anti-patterns terrain (symptômes et correctifs éprouvés)

Ce catalogue recense exclusivement des incidents réellement observés lors de la construction et des essais en conditions réelles du POC multi-rôles, avec le symptôme visible dans Teams/Copilot et le correctif appliqué `[PROUVÉ: retours terrain POC, commits bbad842, 731439e, b2a49c4]`.

---

## 1. Conflit de stockage HTTP 409 et cartes dupliquées à l'installation

- **Symptôme** : à la première ouverture dans Teams, l'utilisateur reçoit un message d'erreur générique (« Impossible de vérifier le dossier… ») suivi de cartes d'accueil ou d'action en double `[PROUVÉ: retour terrain POC, storage.py]`.
- **Cause racine** : Teams envoie quasi simultanément `installationUpdate`, `membersAdded` et parfois un premier message ; deux tours concurrents écrivent la même clé dans `FoundryStorage`, qui renvoie `FoundryStorageConflictError` (HTTP `409`) au perdant `[PROUVÉ: storage.py]`.
- **Correctifs appliqués** :
  1. Dédupliquer l'écran d'installation par `oid` via `set_if_absent` dans le stockage partagé `[PROUVÉ: commit bbad842]`.
  2. Sérialiser les tours concurrents par bureau avec `asyncio.Lock` `[PROUVÉ: storage.py]`.
  3. Ajouter `4` tentatives avec backoff (`0.15 s * (attempt + 1)`) dans `SdkStorageAdapter.set()` sur `FoundryStorageConflictError` / `409` `[PROUVÉ: storage.py]`.

## 2. Double ou triple bulle d'accueil dans Microsoft 365 Copilot

- **Symptôme** : ouvrir un nouveau fil Copilot affiche deux bulles identiques (texte + carte portant le même texte), voire déclenche un accueil non sollicité sur l'ouverture d'un fil Copilot `[PROUVÉ: commit bbad842, technician.py]`.
- **Cause racine** : la réponse `Reply(texte, [carte])` dupliquait le texte hors de la carte, et l'événement d'ajout de membre sur le canal Copilot (`groupChat`) déclenchait le message d'accueil `[PROUVÉ: technician.py, commit bbad842]`.
- **Correctifs appliqués** :
  1. Retourner `Reply("", [card])` (texte vide lorsque la carte porte déjà tout le message) `[PROUVÉ: technician.py]`.
  2. Ignorer le déclencheur d'accueil automatique sur le canal Copilot (`msteams:COPILOT`) `[PROUVÉ: commit bbad842]`.

## 3. Cartes d'approbation non demandées et arguments métier incohérents

- **Symptôme** : lorsqu'un opérateur demande « prépare le dossier de X » (consultation), le modèle affiche spontanément une carte pour signaler un retard ou valider une étape ; ou bien il propose le motif « compte » pour une panne de matériel `[PROUVÉ: commit b2a49c4]`.
- **Cause racine** : le modèle confondait anticipation utile et autorisation d'écriture, et devinait les codes d'énumération d'un outil sans recouper l'étape en cours `[PROUVÉ: commit b2a49c4]`.
- **Correctifs appliqués** :
  1. Ajouter explicitement dans le prompt système : « *Ne prépare une carte que pour une action que la personne a demandée ; si une autre action te semble utile, mentionne-la en une phrase.* » `[PROUVÉ: prompts.py, commit b2a49c4]`.
  2. Préciser dans le skill de procédure que « préparer le dossier » est une **consultation** sans écriture tant que l'opérateur ne la demande pas `[PROUVÉ: skills/procedures-technicien/SKILL.md, commit b2a49c4]`.
  3. Recalculer ou normaliser les motifs déterministes dans `Approvals` (`delay_reason_for()`) au lieu de faire aveuglément confiance au paramètre choisi par le modèle `[PROUVÉ: approvals.py, commit b2a49c4]`.

## 4. Conditionnement de l'utilisateur par des « phrases suggérées »

- **Symptôme** : les notifications et synthèses se terminaient par « *Demandez-moi « relance le support pour… »* », transformant un agent conversationnel en interface à commandes recopiées `[PROUVÉ: commit 731439e]`.
- **Cause racine** : vestige de transition depuis l'ancien mode à boutons, ajouté pour « sécuriser » les démos `[PROUVÉ: retour terrain POC]`.
- **Correctifs appliqués** :
  1. Supprimer toutes les phrases suggérées des réponses, synthèses (`digest.py`) et notifications proactives ; ne conserver les exemples de formulation que dans le guide de démo hors produit `[PROUVÉ: commit 731439e, docs/demo.md]`.
  2. Pour les risques critiques, joindre directement une carte de confirmation prête en un clic plutôt qu'une phrase à recopier `[PROUVÉ: hr_desk.py]`.

## 5. Double alerte entre signalement manuel et balayage proactif

- **Symptôme** : un opérateur signale un retard sur une étape ; le coordinateur reçoit l'alerte, puis le balayage périodique (`sweep`) renvoie une deuxième alerte sur le même retard `[PROUVÉ: commit b2a49c4]`.
- **Cause racine** : le balayage ne tenait pas compte des retards déjà tracés dans les commentaires/signaux du dossier ni des clés d'alerte déjà émises `[PROUVÉ: hr_desk.py]`.
- **Correctifs appliqués** :
  1. Poser la clé de déduplication (`_alert_key(ticket_id, step_key)`) dès la réception d'un signalement manuel `[PROUVÉ: hr_desk.py]`.
  2. Filtrer dans `critical_risks()` tout risque dont l'étape figure déjà dans `delay_signals(detail)` `[PROUVÉ: hr_desk.py, commit b2a49c4]`.

## 6. Amnésie conversationnelle et résurgences d'anciens dossiers de test

- **Symptôme** : après un redémarrage de conteneur ou juste après une notification proactive, « prépare son dossier » répondait « de qui parlez-vous ? » ou rouvrait un ancien dossier de test fixe (`fixture`) `[PROUVÉ: commit bbad842, commit 731439e, retour terrain POC]`.
- **Cause racine** : historique gardé uniquement en RAM (`deque`), TTL trop court (30 min), notifications proactives absentes de l'historique, et fixtures historiques non exclues du portefeuille `[PROUVÉ: retour terrain POC, portfolio.py]`.
- **Correctifs appliqués** :
  1. Persister `agentic-history:{oid}` dans le stockage hôte avec TTL de 12 h `[PROUVÉ: harness.py]`.
  2. Injecter toute notification proactive via `DeskAgent.note(oid, text)` `[PROUVÉ: harness.py, technician.py]`.
  3. Exclure explicitement les dossiers de fixture hérités (`LEGACY_FIXTURES`) du portefeuille de l'agent `[PROUVÉ: portfolio.py, commit bbad842]`.

## 7. Dérive de prompt et latence dépassant le seuil Copilot

- **Symptôme** : le prompt système dépassait plusieurs dizaines de règles détaillées, le modèle hésitait entre outils et les tours atteignaient ~17 s (au-dessus du seuil de confort ~15 s de Copilot) `[PROUVÉ: commit 731439e, retour terrain POC]`.
- **Cause racine** : empilement de rustines dans le prompt système au lieu de règles structurées dans les Agent Skills, plus démarrage à froid des sessions hébergées `[PROUVÉ: commit 731439e, retour terrain POC]`.
- **Correctifs appliqués** :
  1. Raccourcir `prompts.py` aux garde-fous fondamentaux et transférer les procédures dans `SkillsProvider` `[PROUVÉ: commit 731439e]`.
  2. Envoyer un heartbeat `typing` toutes les 4 s et préchauffer les sessions (`bonjour`) avant toute démo `[PROUVÉ: harness.py]`.

## 8. Sessions Foundry hébergées épinglées sur une ancienne version après `azd deploy`

- **Symptôme** : après un redéploiement réussi, les utilisateurs Teams continuent de voir l'ancien comportement ou les anciens correctifs absents `[PROUVÉ: tools/refresh-teams-sessions.ps1]`.
- **Cause racine** : une session d'agent hébergé Foundry reste épinglée sur la version d'agent sur laquelle elle a démarré (même à l'état `idle`) jusqu'à suppression explicite `[PROUVÉ: tools/refresh-teams-sessions.ps1]`.
- **Correctif appliqué** : après chaque déploiement, supprimer les sessions obsolètes via `DELETE .../endpoint/sessions/{id}?api-version=v1` (script `refresh-teams-sessions.ps1`), puis préchauffer chaque profil `[PROUVÉ: tools/refresh-teams-sessions.ps1]`.

## Ce qui reste à qualifier

- **Déduplication multi-instances hors `FoundryStorage`** : si une architecture remplace `FoundryStorage` par un magasin sans contrôle optimiste natif, vérifier la présence d'une opération conditionnelle équivalente à `ETag` / `If-None-Match` pour les clés d'alerte et de jetons `[DÉDUIT: vérifiable par test de concurrence sur le magasin choisi]`.

## Sources

- Retours terrain POC ; commits `bbad842`, `731439e`, `b2a49c4` ; `src/agent/storage.py`, `src/agent/agentic/prompts.py`, `src/agent/agentic/approvals.py`, `src/agent/agentic/portfolio.py`, `src/agent/technician.py`, `src/agent/hr_desk.py`, `tools/refresh-teams-sessions.ps1` (`[PROUVÉ]`).
